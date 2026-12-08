// Pont avec les mods Lua d'UE4SS : voir lua_bridge.hpp et docs/MOD-COMPAT.md.
//
// API C de Lua : UE4SS compile Lua 5.4 en bibliothèque statique, sans l'exporter. Ce mod lie la même cible LuaRaw du
// même arbre RE-UE4SS (mêmes options de compilation, voir native/mod/CMakeLists.txt) et travaille sur les états Lua
// d'UE4SS avec sa propre copie du code de Lua. Possible en 5.4 : l'état ne dépend d'aucune donnée statique comparée par
// adresse (table vide repérée par lastfree == NULL, ltable.h), l'allocateur est porté par l'état.
// Appels vers Lua : toujours protégés (lua_pcall), sur un fil Lua dédié par enregistrement (lua_newthread, ancré dans
// le registre), jamais sur le fil d'un crochet en cours.
#include "lua_bridge.hpp"

#include <algorithm>
#include <cmath>
#include <map>

#include <lua.hpp>

#include "log.hpp"

namespace e33::lua_bridge {
namespace {

struct Entry {
    std::string mod;               // nom du mod Lua qui a enregistré l'état
    lua_State* thread = nullptr;   // fil dédié (même état global que le mod)
    int thread_ref = LUA_NOREF;
    int get_ref = LUA_NOREF;
    int set_ref = LUA_NOREF;
};

std::map<std::string, Entry> g_entries;   // classe du héros → état enregistré
RollFn g_roll;
RoleFn g_role;
constexpr size_t kMaxFields = 32;         // StateSync : 64 champs de mécanique par unité au plus (messages.cpp)

void release(Entry& e)
{
    if (!e.thread) return;
    // Le registre est partagé par tous les fils de l'état : libérer depuis le fil dédié suffit.
    luaL_unref(e.thread, LUA_REGISTRYINDEX, e.get_ref);
    luaL_unref(e.thread, LUA_REGISTRYINDEX, e.set_ref);
    luaL_unref(e.thread, LUA_REGISTRYINDEX, e.thread_ref);   // en dernier : le fil peut être collecté ensuite
    e = Entry{};
}

std::string prefix(const Entry& e) { return "lua:" + e.mod + "."; }

// E33Coop.role() -> "solo" | "host" | "client"
int l_role(lua_State* L)
{
    const std::string r = g_role ? g_role() : std::string("solo");
    lua_pushlstring(L, r.data(), r.size());
    return 1;
}

// E33Coop.roll(flux) -> nombre dans [0,1) tiré sur la graine du combat coop, ou nil hors combat coop.
int l_roll(lua_State* L)
{
    const char* s = lua_tostring(L, 1);
    std::optional<double> v;
    if (s && g_roll) v = g_roll(std::string("Lua:") + s);
    if (v) lua_pushnumber(L, *v); else lua_pushnil(L);
    return 1;
}

// E33Coop.register_state(classe, get, set) ; upvalue 1 : nom du mod.
int l_register_state(lua_State* L)
{
    if (lua_type(L, 1) != LUA_TSTRING || lua_type(L, 2) != LUA_TFUNCTION || lua_type(L, 3) != LUA_TFUNCTION) {
        lua_pushboolean(L, 0);
        return 1;
    }
    Entry e;
    e.mod = lua_tostring(L, lua_upvalueindex(1));
    const std::string cls = lua_tostring(L, 1);
    e.thread = lua_newthread(L);                         // empile le fil
    e.thread_ref = luaL_ref(L, LUA_REGISTRYINDEX);       // et le dépile en l'ancrant
    lua_pushvalue(L, 2);
    e.get_ref = luaL_ref(L, LUA_REGISTRYINDEX);
    lua_pushvalue(L, 3);
    e.set_ref = luaL_ref(L, LUA_REGISTRYINDEX);
    auto it = g_entries.find(cls);
    if (it != g_entries.end()) release(it->second);
    g_entries[cls] = e;
    log().write("lua_state_registered", JsonObj().add("mod", e.mod).add("class", cls));
    lua_pushboolean(L, 1);
    return 1;
}

// Lit la table rendue par get() (au sommet de la pile de t) : champs entiers / booléens, triés par nom.
Fields read_table(lua_State* t)
{
    Fields f;
    if (!lua_istable(t, -1)) return f;
    lua_pushnil(t);
    while (lua_next(t, -2) != 0) {
        if (lua_type(t, -2) == LUA_TSTRING) {   // pas de lua_tostring sur une clé non chaîne : casserait lua_next
            const char* k = lua_tostring(t, -2);
            if (lua_isboolean(t, -1)) f.emplace_back(k, lua_toboolean(t, -1) ? 1 : 0);
            else if (lua_isinteger(t, -1)) f.emplace_back(k, static_cast<int64_t>(lua_tointeger(t, -1)));
            else if (lua_type(t, -1) == LUA_TNUMBER) f.emplace_back(k, static_cast<int64_t>(std::llround(lua_tonumber(t, -1))));
        }
        lua_pop(t, 1);
    }
    std::sort(f.begin(), f.end());
    if (f.size() > kMaxFields) f.resize(kMaxFields);
    return f;
}

// État Lua courant de l'entrée (noms sans préfixe). false si get() a échoué.
bool current(Entry& e, Fields& out)
{
    lua_State* t = e.thread;
    const int top = lua_gettop(t);
    lua_rawgeti(t, LUA_REGISTRYINDEX, e.get_ref);
    if (lua_pcall(t, 0, 1, 0) != LUA_OK) {
        const char* m = lua_tostring(t, -1);
        log().write("lua_state_get_error", JsonObj().add("mod", e.mod).add("error", m ? m : "?"));
        lua_settop(t, top);
        return false;
    }
    out = read_table(t);
    lua_settop(t, top);
    return true;
}

} // namespace

void attach(const std::string& mod_name, lua_State* L)
{
    if (!L) return;
    lua_createtable(L, 0, 4);
    lua_pushinteger(L, 1);
    lua_setfield(L, -2, "version");
    lua_pushcfunction(L, l_role);
    lua_setfield(L, -2, "role");
    lua_pushcfunction(L, l_roll);
    lua_setfield(L, -2, "roll");
    lua_pushlstring(L, mod_name.data(), mod_name.size());
    lua_pushcclosure(L, l_register_state, 1);
    lua_setfield(L, -2, "register_state");
    lua_setglobal(L, "E33Coop");
}

void detach(const std::string& mod_name)
{
    // L'état Lua du mod disparaît avec ses références : on oublie simplement ses entrées.
    for (auto it = g_entries.begin(); it != g_entries.end();) {
        if (it->second.mod == mod_name) it = g_entries.erase(it);
        else ++it;
    }
}

void set_providers(RollFn roll, RoleFn role)
{
    g_roll = std::move(roll);
    g_role = std::move(role);
}

void append_fields(const std::string& hero_class, Fields& out)
{
    auto it = g_entries.find(hero_class);
    if (it == g_entries.end()) return;
    Fields f;
    if (!current(it->second, f)) return;
    const std::string p = prefix(it->second);
    for (auto& [k, v] : f) out.emplace_back(p + k, v);
}

int apply_fields(const std::string& hero_class, const Fields& wanted, int& failed)
{
    auto it = g_entries.find(hero_class);
    if (it == g_entries.end()) return 0;
    Entry& e = it->second;
    const std::string p = prefix(e);
    Fields mine;
    if (!current(e, mine)) { ++failed; return 0; }
    Fields set;   // champs voulus (noms sans préfixe) qui diffèrent d'ici
    for (const auto& [name, value] : wanted) {
        if (name.rfind(p, 0) != 0) continue;
        const std::string k = name.substr(p.size());
        auto m = std::find_if(mine.begin(), mine.end(), [&](const auto& x) { return x.first == k; });
        if (m == mine.end() || m->second != value) set.emplace_back(k, value);
    }
    if (set.empty()) return 0;
    lua_State* t = e.thread;
    const int top = lua_gettop(t);
    lua_rawgeti(t, LUA_REGISTRYINDEX, e.set_ref);
    lua_createtable(t, 0, static_cast<int>(set.size()));
    for (const auto& [k, v] : set) {
        lua_pushinteger(t, static_cast<lua_Integer>(v));
        lua_setfield(t, -2, k.c_str());
    }
    if (lua_pcall(t, 1, 0, 0) != LUA_OK) {
        const char* m = lua_tostring(t, -1);
        log().write("lua_state_set_error", JsonObj().add("mod", e.mod).add("error", m ? m : "?"));
        lua_settop(t, top);
        failed += static_cast<int>(set.size());
        return 0;
    }
    lua_settop(t, top);
    log().write("lua_state_repaired", JsonObj().add("mod", e.mod).add("class", hero_class).add("fields", static_cast<int64_t>(set.size())));
    return static_cast<int>(set.size());
}

} // namespace e33::lua_bridge
