import AppKit
import ApplicationServices

// MARK: - AX helpers

private func axAttr(_ el: AXUIElement, _ key: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success ? v : nil
}
private func axString(_ el: AXUIElement, _ key: String) -> String { (axAttr(el, key) as? String) ?? "" }
private func axChildren(_ el: AXUIElement) -> [AXUIElement] { (axAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
private func axFrame(_ el: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = axAttr(el, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = axAttr(el, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
private func axFind(_ el: AXUIElement, id: String, depth: Int = 0) -> AXUIElement? {
    if depth > 22 { return nil }
    if axString(el, "AXIdentifier") == id { return el }
    for c in axChildren(el) {
        if let f = axFind(c, id: id, depth: depth + 1) { return f }
    }
    return nil
}

struct ChatSnapshot {
    var bubbles: [Bubble]
    var tableFrame: CGRect
    var chat: String
}

let primaryScreenHeight: CGFloat = NSScreen.screens.first?.frame.height ?? 0
func cocoaRect(fromAX r: CGRect) -> NSRect {
    NSRect(x: r.minX, y: primaryScreenHeight - r.maxY, width: r.width, height: r.height)
}

// MARK: - Overlay button

final class OverlayPanel: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Popover content

enum PopoverState {
    case loading(String)
    case success(Transcript)
    case error(String)
    case needsHelp(String)
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class TranscriptViewController: NSViewController {
    var state: PopoverState = .loading("Localizando áudio…") { didSet { render() } }
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onSizeChange: ((NSSize) -> Void)?
    var headerTitle: String = "Transcrição" { didSet { if isViewLoaded { render() } } }

    private let contentWidth: CGFloat = 316
    private let innerWidth: CGFloat = 286
    private let textWidth: CGFloat = 270
    private var stack: NSStackView!
    private let green = NSColor(srgbRed: 0.12, green: 0.68, blue: 0.36, alpha: 1)

    override func loadView() {
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: 100))
        view = root
        stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
        ])
        render()
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, selectable: Bool = false) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.isSelectable = selectable
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
        return l
    }

    private func header(_ title: String = "Transcrição") -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: nil)
        icon.contentTintColor = green
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Fechar")!, target: self, action: #selector(closeTapped))
        close.isBordered = false
        close.imageScaling = .scaleProportionallyDown
        close.contentTintColor = .tertiaryLabelColor
        close.toolTip = "Fechar"
        let row = NSStackView(views: [icon, titleLabel, spacer, close])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
        return row
    }

    private func pillButton(_ title: String, symbol: String, action: Selector) -> NSButton {
        let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!, target: self, action: action)
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.bezelStyle = .rounded
        b.controlSize = .regular
        b.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        b.contentTintColor = green
        return b
    }

    @objc private func closeTapped() { onClose?() }
    @objc private func retryTapped() { onRetry?() }
    @objc private func settingsTapped() { onOpenSettings?() }
    @objc private func copyTapped(_ sender: NSButton) {
        guard case .success(let t) = state else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(formatParagraphs(t.text), forType: .string)
        sender.title = "Copiado!"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak sender] in sender?.title = "Copiar" }
    }

    private func formatDuration(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        return "\(s / 60) min \(s % 60) s"
    }

    private func render() {
        guard isViewLoaded else { return }
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        stack.addArrangedSubview(header(headerTitle))
        switch state {
        case .loading(let message):
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            let l = NSTextField(labelWithString: message)
            l.font = NSFont.systemFont(ofSize: 13)
            l.textColor = .secondaryLabelColor
            let row = NSStackView(views: [spinner, l])
            row.orientation = .horizontal
            row.spacing = 8
            row.alignment = .centerY
            stack.addArrangedSubview(row)

        case .success(let t):
            let dur = t.durationSeconds > 0 ? "Áudio de \(Int(t.durationSeconds.rounded())) s · " : ""
            let meta = label("\(dur)\(t.model) · salvo neste Mac", size: 11, color: .secondaryLabelColor)
            stack.addArrangedSubview(meta)

            let tv = NSTextView()
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.font = NSFont.systemFont(ofSize: 13)
            tv.textColor = .labelColor
            tv.textContainerInset = NSSize(width: 8, height: 8)
            tv.textContainer?.lineFragmentPadding = 2
            tv.isVerticallyResizable = true
            tv.isHorizontallyResizable = false
            tv.autoresizingMask = [.width]
            tv.textContainer?.widthTracksTextView = true
            let maxW: CGFloat = innerWidth - 16
            let formatted = formatParagraphs(t.text)
            let paraStyle = NSMutableParagraphStyle()
            paraStyle.paragraphSpacing = 9
            paraStyle.lineSpacing = 2
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: paraStyle]
            let attributed = NSAttributedString(string: formatted, attributes: attrs)
            let measured = attributed.boundingRect(with: NSSize(width: maxW, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
            let textH = min(max(ceil(measured) + 22, 44), 230)
            tv.frame = NSRect(x: 0, y: 0, width: maxW, height: max(textH, ceil(measured) + 16))
            tv.textStorage?.setAttributedString(attributed)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: innerWidth, height: textH))
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: textH).isActive = true
            scroll.hasVerticalScroller = measured + 22 > 230
            scroll.autohidesScrollers = true
            scroll.drawsBackground = true
            scroll.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06)
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = 8
            scroll.layer?.borderWidth = 1
            scroll.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            scroll.documentView = tv
            stack.addArrangedSubview(scroll)

            let copy = pillButton("Copiar", symbol: "doc.on.doc", action: #selector(copyTapped(_:)))
            let redo = NSButton(title: "Refazer", target: self, action: #selector(retryTapped))
            redo.isBordered = false
            redo.contentTintColor = .secondaryLabelColor
            redo.font = NSFont.systemFont(ofSize: 12)
            redo.toolTip = "Faz uma nova chamada à OpenRouter e substitui o texto salvo"
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [copy, spacer, redo])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
            stack.addArrangedSubview(row)

        case .error(let message):
            let l = label(message, size: 12.5, color: .labelColor, selectable: true)
            stack.addArrangedSubview(l)
            let retry = pillButton("Tentar novamente", symbol: "arrow.clockwise", action: #selector(retryTapped))
            stack.addArrangedSubview(retry)

        case .needsHelp(let message):
            let l = label(message, size: 12.5, color: .labelColor, selectable: true)
            stack.addArrangedSubview(l)
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let settings = pillButton("Abrir Ajustes", symbol: "gearshape", action: #selector(settingsTapped))
            let retry = pillButton("Já liberei", symbol: "arrow.clockwise", action: #selector(retryTapped))
            row.addArrangedSubview(settings)
            row.addArrangedSubview(retry)
            stack.addArrangedSubview(row)
        }
        // Let the popover size itself to the content
        view.layoutSubtreeIfNeeded()
        let h = ceil(stack.fittingSize.height) + 26
        let size = NSSize(width: contentWidth, height: max(h, 70))
        preferredContentSize = size
        view.setFrameSize(size)
        onSizeChange?(size)
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let store = TranscriptStore()
    private let client = OpenRouterClient()
    private let bg = DispatchQueue(label: "transcritor.work", qos: .userInitiated)
    private let defaults = UserDefaults.standard

    private var enabled: Bool = true
    private var timer: Timer?
    private var snapshot: ChatSnapshot?
    private var lastSnapshotAt = Date.distantPast
    private var lastDownloadScan = Date.distantPast

    // Overlay
    private var overlayPanel: OverlayPanel!
    private var overlayButton: NSButton!
    private var overlayBubbleKey: String?
    private var transcribedKeys = Set<String>()

    // Popover / work
    private var popover: NSPopover?
    private var popoverController: TranscriptViewController?
    private var eventMonitors: [Any] = []
    private var lockedKey: String?
    private var currentBubble: Bubble?
    private var activeRequestID = UUID()
    private var transcribedHashForBubble: [String: String] = [:]

    // Downloads fallback
    private var downloadWatchStart: Date?
    private var pendingDownload: (path: String, size: Int64)?

    private let green = NSColor(srgbRed: 0.12, green: 0.68, blue: 0.36, alpha: 1)

    func applicationDidFinishLaunching(_ notification: Notification) {
        enabled = defaults.object(forKey: "enabled") as? Bool ?? true
        clearTempAudioFiles()
        setupStatusItem()
        setupOverlay()
        let t = Timer(timeInterval: 0.08, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if !AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.promptAccessibilityIfNeeded() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceAppActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    /// Se o usuário trocar para outro app (inclusive por Cmd+Tab/Dock), o popup fecha.
    @objc private func workspaceAppActivated(_ note: Notification) {
        guard let p = popover, p.isShown else { return }
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if app.bundleIdentifier == WhatsAppDB.bundleID || app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
        closePopover()
    }

    func menuWillOpen(_ menu: NSMenu) {
        closePopover()
    }

    private func promptAccessibilityIfNeeded() {
        guard enabled, !AXIsProcessTrusted() else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Permita o Transcritor na Acessibilidade"
        alert.informativeText = "Para encontrar os botões de áudio do WhatsApp, o Transcritor precisa da permissão de Acessibilidade.\n\nEm Ajustes do Sistema → Privacidade e Segurança → Acessibilidade, ative o Transcritor. Se ele não aparecer, clique em “+” e selecione o app em ~/Applications."
        alert.addButton(withTitle: "Abrir Ajustes")
        alert.addButton(withTitle: "Depois")
        if alert.runModal() == .alertFirstButtonReturn {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
    }

    // MARK: Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            if let brand = NSImage(named: "StatusIcon") ?? Bundle.main.url(forResource: "StatusIcon", withExtension: "png").flatMap({ NSImage(contentsOf: $0) }) {
                brand.size = NSSize(width: 18, height: 18)
                brand.isTemplate = true
                b.image = brand
            } else {
                b.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Transcritor")
                b.image?.isTemplate = true
            }
            b.toolTip = "Transcritor — transcrição de áudios do WhatsApp"
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem(title: enabled ? "Transcritor · Ativo" : "Transcritor · Desativado", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let on = NSMenuItem(title: "Ativar", action: #selector(activate), keyEquivalent: "")
        on.target = self; on.isEnabled = !enabled; menu.addItem(on)
        let off = NSMenuItem(title: "Desativar", action: #selector(deactivate), keyEquivalent: "")
        off.target = self; off.isEnabled = enabled; menu.addItem(off)
        menu.addItem(.separator())

        let stats = store.stats()
        let kb = Double(stats.bytes) / 1024.0
        let sizeText = kb < 1024 ? String(format: "%.0f KB", kb) : String(format: "%.1f MB", kb / 1024.0)
        let clear = NSMenuItem(title: "Limpar tudo… (\(stats.count) transcrições, \(sizeText))", action: #selector(clearEverything), keyEquivalent: "")
        clear.target = self; menu.addItem(clear)
        menu.addItem(.separator())

        let axOK = AXIsProcessTrusted()
        let axItem = NSMenuItem(title: axOK ? "Acessibilidade: liberada" : "Acessibilidade: pendente — liberar…", action: #selector(fixAccessibility), keyEquivalent: "")
        axItem.target = self; axItem.isEnabled = !axOK; menu.addItem(axItem)

        let dbOK = WhatsAppDB.canRead()
        let dbItem = NSMenuItem(title: dbOK ? "Acesso aos áudios: liberado" : "Acesso aos áudios: pendente — como liberar…", action: #selector(fixAudioAccess), keyEquivalent: "")
        dbItem.target = self; dbItem.isEnabled = !dbOK; menu.addItem(dbItem)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Sair do Transcritor", action: #selector(quit), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit)
    }

    @objc private func activate() { enabled = true; defaults.set(true, forKey: "enabled") }
    @objc private func deactivate() {
        enabled = false; defaults.set(false, forKey: "enabled")
        closePopover()
        hideOverlay()
        downloadWatchStart = nil
        pendingDownload = nil
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func fixAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    private func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func fixAudioAccess() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Libere o acesso aos áudios do WhatsApp"
        alert.informativeText = "Para transcrever com um clique, o Transcritor precisa de Acesso Total ao Disco (leitura somente-leitura do banco de áudios do WhatsApp).\n\nEm Ajustes do Sistema → Privacidade e Segurança → Acesso Total ao Disco, ative o Transcritor. Se ele não aparecer na lista, clique em “+” e selecione o app em ~/Applications.\n\nAlternativa sem essa permissão: no WhatsApp, clique com o botão direito no áudio → “Salvar em Downloads”. Com o popup do Transcritor aberto, o arquivo salvo é detectado e transcrito automaticamente."
        alert.addButton(withTitle: "Abrir Ajustes")
        alert.addButton(withTitle: "Cancelar")
        if alert.runModal() == .alertFirstButtonReturn { openFullDiskAccessSettings() }
    }
    @objc private func fixAudioAccessFromPopover() {
        openFullDiskAccessSettings()
    }

    @objc private func clearEverything() {
        let before = store.stats()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Limpar todas as transcrições?"
        let kb = Double(before.bytes) / 1024.0
        alert.informativeText = String(format: "Serão apagadas %d transcrições salvas (~%.0f KB) e o cache do Transcritor. Nenhuma mensagem ou áudio do WhatsApp será alterado ou apagado.", before.count, kb)
        alert.addButton(withTitle: "Limpar tudo")
        alert.addButton(withTitle: "Cancelar")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let removed = store.clearAll()
        clearTempAudioFiles()
        transcribedKeys.removeAll()
        transcribedHashForBubble.removeAll()
        let done = NSAlert()
        done.messageText = "Tudo limpo"
        let removedKB = Double(removed.bytes) / 1024.0
        done.informativeText = String(format: "Foram removidas %d transcrições (%.0f KB).", removed.count, removedKB)
        done.runModal()
    }

    // MARK: Overlay

    private func setupOverlay() {
        let size = NSSize(width: 108, height: 28)
        overlayPanel = OverlayPanel(size: size)
        overlayButton = NSButton(frame: NSRect(origin: .zero, size: size))
        overlayButton.isBordered = false
        overlayButton.wantsLayer = true
        overlayButton.layer?.backgroundColor = NSColor(srgbRed: 0.09, green: 0.60, blue: 0.33, alpha: 0.97).cgColor
        overlayButton.layer?.cornerRadius = 14
        overlayButton.layer?.borderWidth = 1
        overlayButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        overlayButton.target = self
        overlayButton.action = #selector(overlayClicked)
        overlayButton.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        overlayButton.imagePosition = .imageLeading
        overlayButton.imageHugsTitle = true
        overlayButton.contentTintColor = .white
        overlayButton.appearance = NSAppearance(named: .darkAqua)
        overlayButton.toolTip = "Transcrever com a OpenRouter"
        overlayButton.setButtonType(.momentaryChange)
        overlayButton.autoresizingMask = [.width, .height]
        overlayPanel.contentView?.addSubview(overlayButton)
        setOverlayTitle("Transcrever")
    }

    private func setOverlayTitle(_ title: String) {
        overlayButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
        ])
    }

    private func hideOverlay() {
        if overlayPanel != nil, overlayPanel.isVisible { overlayPanel.orderOut(nil) }
        overlayBubbleKey = nil
    }

    private func showOverlay(for bubble: Bubble, pinned: Bool) {
        let size = NSSize(width: 108, height: 28)
        let br = cocoaRect(fromAX: bubble.frame)
        let table = snapshot.map { cocoaRect(fromAX: $0.tableFrame) } ?? (NSScreen.main?.visibleFrame ?? br)
        let rightX = br.maxX + 8
        let leftX = br.minX - size.width - 8
        let x: CGFloat = (rightX + size.width <= table.maxX - 4) ? rightX : leftX
        let y = br.midY - size.height / 2
        overlayPanel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        overlayBubbleKey = bubble.key
        let busy = (lockedKey == bubble.key && isBusyForCurrent()) || (pinned && lockedKey == bubble.key && transcribedHashForBubble[bubble.key] != nil)
        let title: String
        if lockedKey == bubble.key, popover?.isShown == true, case .loading = popoverController?.state ?? .error("") { title = "Transcrevendo…" }
        else if transcribedKeys.contains(bubble.key) || (lockedKey == bubble.key && popover?.isShown == true && { if case .success = popoverController?.state ?? .error("") { return true } else { return false } }()) { title = "Ver texto" }
        else { title = "Transcrever" }
        _ = busy
        if overlayButton.attributedTitle.string != title { setOverlayTitle(title) }
        overlayButton.layer?.backgroundColor = (title == "Transcrevendo…" ? NSColor(srgbRed: 0.20, green: 0.38, blue: 0.30, alpha: 0.97) : NSColor(srgbRed: 0.09, green: 0.60, blue: 0.33, alpha: 0.97)).cgColor
        if !overlayPanel.isVisible { overlayPanel.orderFrontRegardless() }
    }

    private func isBusyForCurrent() -> Bool {
        if let c = popoverController, case .loading = c.state { return true }
        return false
    }

    @objc private func overlayClicked() {
        guard let key = overlayBubbleKey, let b = snapshot?.bubbles.first(where: { $0.key == key }) else { return }
        showPopover(for: b)
    }

    // MARK: Polling

    @objc private func tick() {
        guard enabled else { hideOverlay(); return }
        let front = NSWorkspace.shared.frontmostApplication
        let wa = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsAppDB.bundleID).first(where: { !$0.isTerminated })
        let popoverOpen = popover?.isShown == true
        let waEngaged = front?.processIdentifier == wa?.processIdentifier || (popoverOpen && front?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
        guard let wa, waEngaged else {
            if !popoverOpen { hideOverlay() }
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastSnapshotAt) >= 0.30 || snapshot == nil {
            lastSnapshotAt = now
            snapshot = readSnapshot(pid: wa.processIdentifier)
        }
        guard let snap = snapshot else { hideOverlay(); return }
        updateDownloadWatcher(now: now)

        let mouse = NSEvent.mouseLocation
        let buttonFrame = overlayPanel.isVisible ? overlayPanel.frame : .zero
        var target: Bubble?
        var pinned = false

        if popoverOpen, let lk = lockedKey, let b = snap.bubbles.first(where: { $0.key == lk }) {
            target = b; pinned = true
        } else if let b = snap.bubbles.first(where: { cocoaRect(fromAX: $0.frame).insetBy(dx: -3, dy: -3).contains(mouse) }) {
            target = b
        } else if overlayPanel.isVisible, buttonFrame.contains(mouse), let k = overlayBubbleKey, let b = snap.bubbles.first(where: { $0.key == k }) {
            target = b
        }
        if let t = target {
            showOverlay(for: t, pinned: pinned)
        } else {
            hideOverlay()
        }
    }

    private func readSnapshot(pid: pid_t) -> ChatSnapshot? {
        let app = AXUIElementCreateApplication(pid)
        guard let winAny = axAttr(app, kAXFocusedWindowAttribute) ?? axAttr(app, kAXWindowsAttribute) else { return nil }
        var window: AXUIElement?
        if CFGetTypeID(winAny) == AXUIElementGetTypeID() { window = (winAny as! AXUIElement) }
        else if let arr = winAny as? [AXUIElement] { window = arr.first }
        guard let win = window, let table = axFind(win, id: "ChatMessagesTableView") else { return nil }
        let header = axFind(win, id: "NavigationBar_HeaderViewButton")
        let chat = cleanLabel(axString(header ?? table, kAXDescriptionAttribute))
        let tableFrame = axFrame(table)
        var bubbles: [Bubble] = []
        var occurrences: [String: Int] = [:]
        for row in axChildren(table) {
            guard axString(row, "AXIdentifier") == "WAMessageBubbleTableViewCell" else { continue }
            let desc = axString(row, kAXDescriptionAttribute)
            let norm = cleanLabel(desc)
            let occ = occurrences[norm, default: 0]
            occurrences[norm] = occ + 1
            if let b = parseMediaBubble(desc: desc, frame: axFrame(row), chat: chat, occurrence: occ) {
                // skip fully off-screen rows
                if b.frame.maxY > tableFrame.minY + 2 && b.frame.minY < tableFrame.maxY - 2 { bubbles.append(b) }
            }
        }
        return ChatSnapshot(bubbles: bubbles, tableFrame: tableFrame, chat: chat)
    }

    // MARK: Popover

    private func showPopover(for bubble: Bubble) {
        if popover?.isShown == true, lockedKey == bubble.key { return }
        closePopover()
        currentBubble = bubble
        lockedKey = bubble.key
        pendingDownload = nil
        let ctrl = TranscriptViewController()
        ctrl.onClose = { [weak self] in self?.closePopover() }
        ctrl.onRetry = { [weak self] in self?.retryOrRedo() }
        ctrl.onOpenSettings = { [weak self] in self?.openFullDiskAccessSettings() }
        ctrl.headerTitle = bubble.kind == .video ? "Transcrição do vídeo" : "Transcrição"
        ctrl.state = .loading(bubble.kind == .video ? "Localizando vídeo…" : "Localizando áudio…")
        let pop = NSPopover()
        pop.contentViewController = ctrl
        pop.behavior = .applicationDefined // stays open while the user right-clicks "Salvar em Downloads" no WhatsApp; fecha pelo X
        pop.animates = true
        pop.delegate = self
        pop.contentSize = ctrl.preferredContentSize
        ctrl.onSizeChange = { [weak pop] size in pop?.contentSize = size }
        popover = pop
        popoverController = ctrl
        // keep button pinned while the popover is open
        showOverlay(for: bubble, pinned: true)
        let edge: NSRectEdge = overlayPanel.frame.midX > (NSScreen.main?.visibleFrame.midX ?? 700) ? .minX : .maxX
        pop.show(relativeTo: overlayButton.bounds, of: overlayButton, preferredEdge: edge)
        installOutsideClickMonitors()
        startRequest(for: bubble, force: false)
    }

    // Fecha o popup ao clicar fora dele (em qualquer app), sem depender de foco.
    private func installOutsideClickMonitors() {
        removeOutsideClickMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.handleOutsideClick() }) {
            eventMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handleOutsideClick()
            return event
        }) {
            eventMonitors.append(local)
        }
    }

    private func removeOutsideClickMonitors() {
        for m in eventMonitors { NSEvent.removeMonitor(m) }
        eventMonitors.removeAll()
    }

    private func handleOutsideClick() {
        guard let p = popover, p.isShown else { return }
        let loc = NSEvent.mouseLocation
        if let w = p.contentViewController?.view.window, w.frame.contains(loc) { return }
        if overlayPanel != nil, overlayPanel.isVisible, overlayPanel.frame.contains(loc) { return }
        // No modo alternativo (sem Acesso Total ao Disco) o popup fica aberto enquanto o usuário
        // usa o menu de contexto do WhatsApp para "Salvar em Downloads"; o X sempre fecha.
        if downloadWatchStart != nil, let c = popoverController {
            switch c.state {
            case .needsHelp, .error: return
            default: break
            }
        }
        closePopover()
    }

    private func closePopover() {
        removeOutsideClickMonitors()
        if let p = popover { p.delegate = nil; p.close(); popover = nil }
        popoverController = nil
        lockedKey = nil
        currentBubble = nil
        activeRequestID = UUID() // invalidate UI callbacks
        downloadWatchStart = nil
        pendingDownload = nil
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitors()
        popover = nil
        popoverController = nil
        lockedKey = nil
        currentBubble = nil
        activeRequestID = UUID()
        downloadWatchStart = nil
        pendingDownload = nil
    }

    private func retryOrRedo() {
        guard let b = currentBubble else { return }
        if case .success = popoverController?.state {
            startRequest(for: b, force: true) // explicit "Refazer": only way to spend API again
        } else {
            startRequest(for: b, force: false)
        }
    }

    // MARK: Transcription flow

    private func startRequest(for bubble: Bubble, force: Bool) {
        let rid = UUID()
        activeRequestID = rid
        pendingDownload = nil
        downloadWatchStart = nil
        let bubbleKey = bubble.key
        if popoverController != nil {
            popoverController?.state = .loading(force ? "Refazendo transcrição…" : (bubble.kind == .video ? "Localizando vídeo…" : "Localizando áudio…"))
        }
        // Already-transcribed bubble and not forcing: resolve hash to hit cache; we still need the audio for the content hash.
        bg.async { [weak self] in
            guard let self else { return }
            let result = WhatsAppDB.resolve(bubble)
            DispatchQueue.main.async {
                guard rid == self.activeRequestID, self.lockedKey == bubbleKey else { return }
                switch result {
                case .success(let url):
                    self.handleResolvedURL(url, bubble: bubble, rid: rid, force: force)
                case .failure(let err):
                    self.handleResolveFailure(err, bubble: bubble, rid: rid)
                }
            }
        }
    }

    private func handleResolvedURL(_ url: URL, bubble: Bubble, rid: UUID, force: Bool) {
        let bubbleKey = bubble.key
        bg.async { [weak self] in
            guard let self else { return }
            let hash = (try? sha256Hex(of: url)) ?? ""
            if !force, !hash.isEmpty, let cached = self.store.get(hash) {
                DispatchQueue.main.async {
                    self.transcribedKeys.insert(bubbleKey)
                    self.transcribedHashForBubble[bubbleKey] = hash
                    if rid == self.activeRequestID, self.lockedKey == bubbleKey, let c = self.popoverController { c.state = .success(cached) }
                }
                return
            }
            DispatchQueue.main.async { self.transcribe(url: url, hash: hash, bubble: bubble, rid: rid) }
        }
    }

    private func transcribe(url: URL, hash: String, bubble: Bubble, rid: UUID) {
        guard rid == activeRequestID, lockedKey == bubble.key, let ctrl = popoverController else { return }
        ctrl.state = .loading(bubble.kind == .video ? "Extraindo o áudio do vídeo…" : "Transcrevendo com Whisper…")
        Task { [weak self] in
            guard let self else { return }
            var tempAudio: URL?
            defer { if let t = tempAudio { try? FileManager.default.removeItem(at: t) } }
            do {
                let uploadURL: URL
                if bubble.kind == .video {
                    let extracted = try await AudioExtractor.extractAudio(from: url)
                    tempAudio = extracted
                    uploadURL = extracted
                    DispatchQueue.main.async {
                        if rid == self.activeRequestID, self.lockedKey == bubble.key, let c = self.popoverController {
                            c.state = .loading("Transcrevendo com Whisper…")
                        }
                    }
                } else {
                    uploadURL = url
                }
                let t = try await self.client.transcribe(fileURL: uploadURL)
                if !hash.isEmpty { self.store.save(hash: hash, transcript: t); self.transcribedHashForBubble[bubble.key] = hash }
                DispatchQueue.main.async {
                    self.transcribedKeys.insert(bubble.key)
                    if rid == self.activeRequestID, self.lockedKey == bubble.key, let c = self.popoverController { c.state = .success(t) }
                }
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                DispatchQueue.main.async {
                    if rid == self.activeRequestID, self.lockedKey == bubble.key, let c = self.popoverController { c.state = .error(msg) }
                }
            }
        }
    }

    private func handleResolveFailure(_ err: ResolveError, bubble: Bubble, rid: UUID) {
        guard rid == activeRequestID, let c = popoverController else { return }
        if case .noDiskAccess = err {
            let msg = "Para transcrever com 1 clique, libere o Acesso Total ao Disco para o Transcritor.\n\nAlternativa agora: no WhatsApp, clique com o botão direito neste áudio → “Salvar em Downloads”. Eu detecto o arquivo salvo e transcrevo sozinho."
            c.state = .needsHelp(msg)
        } else {
            let base = err.errorDescription ?? "Não foi possível localizar o áudio."
            c.state = .error(base + "\n\nDica: clique com o botão direito no áudio → “Salvar em Downloads” e eu detecto o arquivo.")
        }
        startDownloadWatcher()
    }

    // MARK: Downloads fallback (no Full Disk Access needed)

    private func startDownloadWatcher() {
        pendingDownload = nil
        downloadWatchStart = Date()
        lastDownloadScan = .distantPast
    }

    private func downloadsDir() -> URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    private func updateDownloadWatcher(now: Date) {
        guard let start = downloadWatchStart, let dir = downloadsDir() else { return }
        guard now.timeIntervalSince(lastDownloadScan) >= 0.45 else { return }
        lastDownloadScan = now
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let exts: Set<String> = ["ogg", "opus", "oga", "m4a", "mp3", "wav", "flac", "aac"]
        var best: (URL, Date, Int64)?
        for u in urls where exts.contains(u.pathExtension.lowercased()) {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, let m = v.contentModificationDate, let size = v.fileSize else { continue }
            guard m >= start.addingTimeInterval(-1.0), size > 128 else { continue }
            if best == nil || m > best!.1 { best = (u, m, Int64(size)) }
        }
        guard let (url, _, size) = best else { return }
        if let p = pendingDownload, p.path == url.path, p.size == size {
            // stable size on two consecutive scans → ready
            pendingDownload = nil
            downloadWatchStart = nil
            guard let bubble = currentBubble, let rid = Optional(activeRequestID) else { return }
            let bubbleKey = bubble.key
            bg.async { [weak self] in
                guard let self else { return }
                let hash = (try? sha256Hex(of: url)) ?? ""
                if !hash.isEmpty, let cached = self.store.get(hash) {
                    DispatchQueue.main.async {
                        self.transcribedKeys.insert(bubbleKey)
                        if rid == self.activeRequestID, self.lockedKey == bubbleKey, let c = self.popoverController { c.state = .success(cached) }
                    }
                    return
                }
                DispatchQueue.main.async { self.transcribe(url: url, hash: hash, bubble: bubble, rid: rid) }
            }
        } else {
            pendingDownload = (url.path, size)
        }
    }
}
