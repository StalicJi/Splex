// 將 AppKit 的 NSEvent 轉換成 libghostty 的輸入結構。
//
// 轉換規則改寫自 Ghostty macOS App（MIT License, Copyright (c) 2024 Mitchell Hashimoto,
// Ghostty contributors）：macos/Sources/Ghostty/NSEvent+Extension.swift、Ghostty.Input.swift。
// 授權全文見 THIRD_PARTY_NOTICES.md。

import AppKit
import GhosttyKit

enum GhosttyInput {
    static func mods(from flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

        // 左右側修飾鍵：Ghostty 的 macos-option-as-alt 等設定需要區分左右。
        let rawFlags = flags.rawValue
        if rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(mods)
    }

    static func modifierFlags(from mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    /// 建立鍵盤事件。`text` 與 `composing` 需由呼叫端在 C 字串生命週期內另外設定。
    static func keyEvent(
        from event: NSEvent,
        action: ghostty_input_action_e,
        translationMods: NSEvent.ModifierFlags? = nil
    ) -> ghostty_input_key_s {
        var keyEvent = ghostty_input_key_s()
        keyEvent.action = action
        keyEvent.keycode = UInt32(event.keyCode)
        keyEvent.text = nil
        keyEvent.composing = false
        keyEvent.mods = mods(from: event.modifierFlags)

        // macOS 無法直接得知哪些修飾鍵參與了文字轉換。沿用 Ghostty 的經驗法則：
        // control 與 command 永遠不參與文字轉換，其餘視為已被消耗。
        keyEvent.consumed_mods = mods(
            from: (translationMods ?? event.modifierFlags).subtracting([.control, .command]))

        keyEvent.unshifted_codepoint = 0
        if event.type == .keyDown || event.type == .keyUp {
            keyEvent.unshifted_codepoint = unshiftedCodepoint(
                modifiers: event.modifierFlags, characters: event.characters(byApplyingModifiers:))
        }
        return keyEvent
    }

    /// Ghostty 用這個值比對快捷鍵，也用它編碼 kitty keyboard 的鍵碼。
    /// 注音等非拉丁鍵盤不帶修飾鍵時，C 鍵是「ㄏ」，按著 Command 系統才會轉成 c。
    /// 這裡若回報「ㄏ」，Cmd+C 會編碼成 Cmd+ㄏ，Claude Code 這類應用程式會把它當成輸入的文字。
    /// 拉丁鍵盤維持不帶修飾鍵的字元，只有非拉丁字元才改看 Command 的對照。
    static func unshiftedCodepoint(
        modifiers: NSEvent.ModifierFlags,
        characters: (NSEvent.ModifierFlags) -> String?
    ) -> UInt32 {
        var unshifted = characters([])
        if modifiers.contains(.command), unshifted?.allSatisfy(\.isASCII) == false {
            unshifted = characters(.command)
        }
        return unshifted?.unicodeScalars.first?.value ?? 0
    }

    /// 要隨按鍵事件送給 Ghostty 的文字。控制字元交給 Ghostty 自己編碼，功能鍵（PUA 區段）不送文字。
    static func characters(for event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            if (0xF700...0xF8FF).contains(scalar.value) {
                return nil
            }
        }
        return characters
    }

    static func mouseButton(fromButtonNumber buttonNumber: Int) -> ghostty_input_mouse_button_e {
        switch buttonNumber {
        case 0: GHOSTTY_MOUSE_LEFT
        case 1: GHOSTTY_MOUSE_RIGHT
        case 2: GHOSTTY_MOUSE_MIDDLE
        case 3: GHOSTTY_MOUSE_EIGHT  // 上一頁鍵
        case 4: GHOSTTY_MOUSE_NINE   // 下一頁鍵
        default: GHOSTTY_MOUSE_UNKNOWN
        }
    }

    /// 捲動修飾值是 packed bitmask：bit 0 為高精度（觸控板），bit 1~3 為慣性捲動階段。
    static func scrollMods(for event: NSEvent) -> ghostty_input_scroll_mods_t {
        var value: Int32 = event.hasPreciseScrollingDeltas ? 1 : 0
        value |= Int32(momentum(from: event.momentumPhase).rawValue) << 1
        return ghostty_input_scroll_mods_t(value)
    }

    private static func momentum(from phase: NSEvent.Phase) -> ghostty_input_mouse_momentum_e {
        switch phase {
        case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: GHOSTTY_MOUSE_MOMENTUM_NONE
        }
    }
}
