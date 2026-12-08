#pragma once
// Manettes XInput : état combiné des 4 manettes (boutons en OU, gâchettes au maximum), sans lier xinput à la
// compilation.

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

namespace e33::xinput {

constexpr WORD kRightShoulder = 0x0200;  // XINPUT_GAMEPAD_RIGHT_SHOULDER (RB)
constexpr BYTE kTriggerThreshold = 30;   // XINPUT_GAMEPAD_TRIGGER_THRESHOLD

struct State { WORD buttons = 0; BYTE lt = 0, rt = 0; };

inline State state()
{
    struct Pad { DWORD packet; WORD buttons; BYTE lt, rt; SHORT lx, ly, rx, ry; };
    using GetState = DWORD(WINAPI*)(DWORD, Pad*);
    static GetState get = [] {
        HMODULE m = LoadLibraryW(L"xinput1_4.dll");
        if (!m) m = LoadLibraryW(L"xinput9_1_0.dll");
        return m ? reinterpret_cast<GetState>(GetProcAddress(m, "XInputGetState")) : nullptr;
    }();
    State all;
    if (!get) return all;
    for (DWORD i = 0; i < 4; ++i) {
        Pad p{};
        if (get(i, &p) != 0) continue;
        all.buttons |= p.buttons;
        if (p.lt > all.lt) all.lt = p.lt;
        if (p.rt > all.rt) all.rt = p.rt;
    }
    return all;
}

inline bool left_trigger_down() { return state().lt > kTriggerThreshold; }   // LT / L2

}  // namespace e33::xinput
