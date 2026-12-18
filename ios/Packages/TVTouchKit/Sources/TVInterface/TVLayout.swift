import Foundation

/// Lays out the TV interface in normalized coordinates so it scales to any TV
/// (sizes are fractions of the TV height; `aspect` = width / height keeps squares square).
public enum TVLayout {
    public static let keyRowsLetters = ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm"]
    public static let keyRowsSymbols = ["1234567890", "-/:;()$&@\"", "#=+_*%!?',", ".\\<>[]{}"]

    public static func elements(_ s: TVUIState, aspect: Double) -> [TVElement] {
        if s.setup != nil { return [] }   // the guide owns the screen (see `setupElements`)
        let a = max(0.5, aspect)
        var out: [TVElement] = []
        let u = 0.01                  // 1 % of height
        let ux = u / a                // the same length along x
        // Above the on-screen keyboard (top 0.58) panels use compact rows so nothing hides behind it.
        let compact = s.keyboard != nil
        let rowH = (compact ? 5.2 : 7) * u
        let gapR = (compact ? 0.8 : 1.2) * u

        func panel(width wx: Double, rows: Int, top: Double? = nil) -> NRect {
            let h = min(compact ? 0.55 : 0.86, Double(rows) * (rowH + gapR) + 6 * u)
            let w = wx
            return NRect((1 - w) / 2, compact ? 0.02 : (top ?? (1 - h) / 2), w, h)
        }
        func rows(in p: NRect, _ i: Int) -> NRect {
            NRect(p.x + 3 * ux, p.y + 3 * u + Double(i) * (rowH + gapR), p.w - 6 * ux, rowH)
        }

        if s.isModal { out.append(TVElement("scrim", .scrim, NRect(0, 0, 1, 1), .closePanel)) }

        switch s.panel {
        case .none:
            break
        case .menu:
            let items: [(String, String, TVAction, TVElement.Style)] = [
                ("tv.menu.settings", "gearshape", .openSettings, .normal),
                ("tv.menu.computers", "desktopcomputer", .openComputers, .normal),
                ("tv.menu.keyboard", "keyboard", .remoteKeyboard, .normal),
                ("tv.menu.recalibrate", "scope", .recalibrate, .normal),
                (s.paused ? "tv.menu.resume" : "tv.menu.pause", s.paused ? "play" : "pause", .togglePause, .normal),
                ("tv.menu.disconnect", "xmark.circle", .disconnect, .destructive),
                ("tv.menu.close", "chevron.down", .closePanel, .normal),
            ]
            let p = panel(width: 0.34, rows: items.count + 1)
            out.append(TVElement("panel", .panel, p))
            out.append(TVElement("menu.title", .title(s.connectedName ?? "TVTouch"), rows(in: p, 0)))
            for (i, it) in items.enumerated() {
                out.append(TVElement("menu.\(i)", .button(it.0, icon: it.1, style: it.3), rows(in: p, i + 1), it.2))
            }
        case .settings:
            let p = panel(width: 0.5, rows: 10)
            out.append(TVElement("panel", .panel, p))
            out.append(TVElement("set.title", .title("tv.settings.title"), rows(in: p, 0)))
            let modes = ["tv.mode.auto", "tv.mode.touch", "tv.mode.dwell"]
            let sel = ["auto", "touch", "dwell"].firstIndex(of: s.settings.detectMode.rawValue) ?? 0
            let r1 = rows(in: p, 1)
            for i in 0..<3 {
                let w = r1.w / 3
                out.append(TVElement("set.mode.\(i)", .segmented(modes, selected: sel, index: i),
                                     NRect(r1.x + Double(i) * w, r1.y, w, r1.h), .setDetectMode(i)))
            }
            out.append(TVElement("set.sens", .slider("tv.settings.sensitivity", value: s.settings.sensitivity), rows(in: p, 2), .slider(.sensitivity)))
            let toggles: [(TVSettingKey, String)] = [(.realTouch, "tv.settings.realTouch"), (.touchVisuals, "tv.settings.touchVisuals"),
                                                     (.showRings, "tv.settings.showRings"), (.hoverCursor, "tv.settings.hoverCursor"),
                                                     (.fastMode, "tv.settings.fastMode")]
            for (i, t) in toggles.enumerated() {
                out.append(TVElement("set.\(t.0.rawValue)", .toggle(t.1, on: s.settings.flag(t.0)), rows(in: p, 3 + i), .toggle(t.0)))
            }
            out.append(TVElement("set.recal", .button("tv.menu.recalibrate", icon: "scope", style: .normal), rows(in: p, 8), .recalibrate))
            out.append(TVElement("set.close", .button("tv.menu.close", icon: "chevron.down", style: .normal), rows(in: p, 9), .closePanel))
        case .computers:
            let shown = Array(s.computers.prefix(6))
            let p = panel(width: 0.52, rows: shown.count + 3)
            out.append(TVElement("panel", .panel, p))
            out.append(TVElement("pc.title", .title("tv.computers.title"), rows(in: p, 0)))
            for (i, c) in shown.enumerated() {
                let r = rows(in: p, i + 1)
                let del = 9 * ux
                out.append(TVElement("pc.\(c.id)", .item(c.title, subtitle: c.subtitle, selected: c.title == s.connectedName),
                                     NRect(r.x, r.y, r.w - del - ux, r.h), .connect(c.id)))
                out.append(TVElement("pc.del.\(c.id)", .button("", icon: "trash", style: .destructive),
                                     NRect(r.x + r.w - del, r.y, del, r.h), .deleteComputer(c.id)))
            }
            out.append(TVElement("pc.add", .button("tv.computers.add", icon: "plus", style: .primary), rows(in: p, shown.count + 1), .openForm))
            out.append(TVElement("pc.close", .button("tv.menu.close", icon: "chevron.down", style: .normal), rows(in: p, shown.count + 2), .closePanel))
        case .form:
            let p = panel(width: 0.5, rows: 8, top: 0.04)
            out.append(TVElement("panel", .panel, p))
            out.append(TVElement("form.title", .title("tv.form.title"), rows(in: p, 0)))
            let labels: [TVFormField: String] = [.name: "tv.form.name", .host: "tv.form.host", .port: "tv.form.port",
                                                 .user: "tv.form.user", .password: "tv.form.password"]
            for (i, f) in TVFormField.allCases.enumerated() {
                out.append(TVElement("form.\(f.rawValue)", .field(labels[f]!, value: s.form[f], secure: f == .password,
                                                                 focused: s.form.focused == f && s.keyboard != nil),
                                     rows(in: p, i + 1), .focusField(f)))
            }
            let r = rows(in: p, 6)
            out.append(TVElement("form.ok", .button("tv.form.connect", icon: "display", style: .primary), NRect(r.x, r.y, r.w / 2 - ux, r.h), .submitForm))
            out.append(TVElement("form.cancel", .button("tv.form.cancel", icon: "xmark", style: .normal), NRect(r.x + r.w / 2 + ux, r.y, r.w / 2 - ux, r.h), .openComputers))
            if let e = s.errorKey { out.append(TVElement("form.err", .label(e, verbatim: false), rows(in: p, 7))) }
        }

        if let kb = s.keyboard { out += keyboard(kb, aspect: a) }

        // Status line (only when no picture yet) and the floating ball, always on top.
        if !s.remoteConnected && !compact {
            out.append(TVElement("status", .label(s.statusKey, verbatim: false), NRect(0.03, 0.93, 0.7, 5 * u)))
        }
        let r = 4.5 * u
        // The keyboard owns the bottom of the screen: lift the ball above it while it is open.
        let by = compact && s.ballCenter.y + r > 0.57 ? 0.08 : s.ballCenter.y
        out.append(TVElement("ball", .ball, NRect(s.ballCenter.x - r / a, by - r, 2 * r / a, 2 * r), .ball))
        return out
    }

    static func keyboard(_ kb: TVKeyboardState, aspect a: Double) -> [TVElement] {
        var out: [TVElement] = []
        let top = 0.58, h = 0.40, gap = 0.008
        out.append(TVElement("kb.bg", .panel, NRect(0.04, top, 0.92, h)))
        let rowsText = kb.symbols ? keyRowsSymbols : keyRowsLetters
        let rowH = (h - 6 * gap) / 5
        let keyW = 0.92 / 10.6
        for (ri, row) in rowsText.enumerated() {
            let chars = Array(row)
            var x = 0.04 + (0.92 - Double(chars.count) * keyW) / 2
            let y = top + gap + Double(ri) * (rowH + gap)
            if ri == 3 {
                out.append(TVElement("kb.shift", .key("⇧", highlighted: kb.shift), NRect(0.05, y, keyW * 1.4, rowH), .keyShift))
                out.append(TVElement("kb.bs", .key("⌫", highlighted: false), NRect(0.95 - keyW * 1.4, y, keyW * 1.4, rowH), .keyBackspace))
            }
            for c in chars {
                var s = String(c)
                if kb.shift && !kb.symbols { s = s.uppercased() }
                out.append(TVElement("kb.k.\(ri).\(s)", .key(s, highlighted: false), NRect(x + gap / 2, y, keyW - gap, rowH), .key(s)))
                x += keyW
            }
        }
        let y = top + gap + 4 * (rowH + gap)
        out.append(TVElement("kb.sym", .key(kb.symbols ? "ABC" : "?123", highlighted: false), NRect(0.05, y, keyW * 1.6, rowH), .keySymbols))
        out.append(TVElement("kb.space", .key("␣", highlighted: false), NRect(0.05 + keyW * 1.7, y, keyW * 5.2, rowH), .key(" ")))
        out.append(TVElement("kb.enter", .key("↵", highlighted: false), NRect(0.05 + keyW * 7.0, y, keyW * 1.6, rowH), .keyEnter))
        out.append(TVElement("kb.hide", .key("⌄", highlighted: false), NRect(0.95 - keyW * 1.4, y, keyW * 1.4, rowH), .keyHide))
        return out
    }

    /// Band the setup guide uses. It must stay clear of every calibration pattern so it can be
    /// drawn on top of them: QR codes sit in the corners (y ≤ 0.14, x ≤ 0.09 or ≥ 0.91), dot rows at
    /// y = 0.08, 0.36, 0.64, 0.92 (Ø 0.02·W), crosses at y = 0.1, 0.5, 0.9. y 0.15…0.33 is free.
    public static let setupBand = NRect(0.2, 0.15, 0.6, 0.18)

    /// The setup guide (placement, calibration progress, touch test, result).
    public static func setupElements(_ setup: TVSetup) -> [TVElement] {
        let b = setupBand
        let line = b.h / 4
        func row(_ i: Double, _ h: Double = line) -> NRect { NRect(b.x + 0.02, b.y + 0.012 + i * line, b.w - 0.04, h) }
        var out = [TVElement("setup.panel", .panel, b)]
        switch setup {
        case .place(let n):
            let k = max(0, min(4, n))
            out.append(TVElement("setup.title", .title("tv.setup.place.title"), row(0)))
            out.append(TVElement("setup.body", .label("tv.setup.place.body", verbatim: false), row(1, line * 1.5)))
            out.append(TVElement("setup.seen", .label(String(repeating: "●", count: k) + String(repeating: "○", count: 4 - k) + "  \(k)/4", verbatim: true), row(2.6)))
        case let .calibrating(key, f):
            out.append(TVElement("setup.title", .title("tv.setup.calib.title"), row(0)))
            out.append(TVElement("setup.body", .label(key, verbatim: false), row(1)))
            out.append(TVElement("setup.progress", .progress(max(0, min(1, f))), row(2.4, line * 0.35)))
        case let .touchTest(i, n):
            out.append(TVElement("setup.title", .title("tv.setup.touch.title"), row(0)))
            out.append(TVElement("setup.body", .label("tv.setup.touch.body", verbatim: false), row(1, line * 1.5)))
            out.append(TVElement("setup.seen", .label("\(i)/\(n)", verbatim: true), row(2.6)))
        case .done(let rms):
            out.append(TVElement("setup.title", .title("tv.setup.done.title"), row(0)))
            out.append(TVElement("setup.body", .label(String(format: "RMS %.1f px", rms), verbatim: true), row(1)))
        case let .failed(hint, n):
            out.append(TVElement("setup.title", .title("tv.setup.failed.title"), row(0)))
            out.append(TVElement("setup.body", .label(hint, verbatim: true), row(1, line * 1.5)))
            out.append(TVElement("setup.retry", .label("↻ \(max(0, n))s", verbatim: true), row(2.6)))
        }
        return out
    }
}
