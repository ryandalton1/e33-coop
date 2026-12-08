// Pont avec les mods Lua d'UE4SS (fork, docs/MOD-COMPAT.md) : un mod Lua tiers peut confier au mod coop une partie de
// son état de combat (entiers / booléens) et tirer ses nombres au hasard sur la graine du combat.
//  - au démarrage de chaque mod Lua (on_lua_start), une table globale E33Coop est posée dans son état Lua :
//      E33Coop.version, E33Coop.role(), E33Coop.roll(flux), E33Coop.register_state(classe_du_heros, get, set) ;
//  - l'état enregistré pour la classe d'un héros s'ajoute à ses champs de mécanique (game::mechanic_fields) sous le nom
//    « lua:<mod>.<champ> » : il est donc haché, comparé et réparé comme les autres (hôte → clients au début du tour),
//    sans rien changer aux messages réseau.
// Tout se passe sur le thread du jeu (crochets Lua et tick du mod coop).
#pragma once

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <utility>
#include <vector>

struct lua_State;

namespace e33::lua_bridge {

using Fields = std::vector<std::pair<std::string, int64_t>>;
using RollFn = std::function<std::optional<double>(const std::string& stream)>;   // nullopt : hors combat coop
using RoleFn = std::function<std::string()>;                                      // "solo" | "host" | "client"

// Démarrage / arrêt d'un mod Lua (dllmain : on_lua_start / on_lua_stop).
void attach(const std::string& mod_name, lua_State* L);
void detach(const std::string& mod_name);

// Fournis par le mod coop (coop::init) : tirage sur la graine du combat et rôle courant.
void set_providers(RollFn roll, RoleFn role);

// Champs « lua:… » de l'état enregistré pour cette classe de héros (vide sinon), ajoutés à out.
void append_fields(const std::string& hero_class, Fields& out);

// Réparation : renvoie au mod Lua les champs « lua:… » voulus qui diffèrent. Rend le nombre de champs corrigés.
int apply_fields(const std::string& hero_class, const Fields& wanted, int& failed);

} // namespace e33::lua_bridge
