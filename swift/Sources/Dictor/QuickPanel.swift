import AppKit

// Поповер меню-бара по дизайну 1d/1e: статус + тумблер, языки строкой,
// микрофон, «Недавнее» (1/5/10 записей — по настройке, hover-действия),
// статистика, футер. Открывается левым кликом по глифу.

@MainActor
protocol QuickPanelDelegate: AnyObject {
    func quickPanelDidToggleEnabled(_ enabled: Bool)
    func quickPanelDidSelectInputDevice(uid: String)
    func quickPanelDidCopyRecent(text: String)
    func quickPanelDidPasteRecent(text: String)
    func quickPanelOpenSettings()
    func quickPanelOpenLanguages()
    func quickPanelOpenHistory()
    func quickPanelQuit()
    func quickPanelInstallUpdate()
    func quickPanelStatusPrimaryAction()
    func quickPanelStatusSecondaryAction()
}

struct QuickPanelState {
    var enabled: Bool
    var language: DictationLanguage
    /// UID выбранного микрофона, пусто — системный. Не имя: у двух одинаковых
    /// микрофонов оно общее.
    var selectedMicrophoneUID: String
    /// Выбранный микрофон отказал, и запись идёт с системного: что об этом
    /// сказать. `nil` — всё в порядке.
    var microphoneFailure: String?
    var devices: [AudioInputDevice]
    var recent: [TranscriptHistoryEntry]
    /// История может быть выключена в настройках — тогда пустое «Недавнее»
    /// обязано назвать причину, а не обещать «первая диктовка появится здесь».
    var historyKeepingEnabled: Bool
    var interfaceLanguage: InterfaceLanguage
    /// Версия, которую предлагает канал обновлений, если она есть. Панель —
    /// то, что открывается левым кликом, то есть единственное меню, которое
    /// человек вообще видит; предложение обновиться обязано быть и здесь.
    var availableUpdateVersion: String?
    var installedVersion: String
    /// Состояние службы — одно из девяти (макет 8b). Панель показывает его
    /// теми же словами, что и подвал окна.
    var serviceStatus: ServiceStatusKind
}

/// Панель закрывает только Esc; остальные нажатия — чужие, их не трогаем.
func quickPanelCloses(onKeyCode keyCode: UInt16) -> Bool {
    keyCode == UInt16(ESCAPE_KEYCODE)
}

@MainActor
final class DictorQuickPanel: NSPanel {
    weak var quickDelegate: QuickPanelDelegate?
    var state: QuickPanelState
    private let contentStack = NSStackView()
    private var waveView: QuickPanelWaveView?
    private var outsideMonitors: [Any] = []
    /// Пересборка, отложенная до конца хода тумблера (см. apply(state:)).
    private var pendingRebuild: DispatchWorkItem?
    private var copyResetWorkItem: DispatchWorkItem?
    /// Стекло создаётся один раз: панель пересобирается на каждое изменение
    /// состояния, и новое размытие при каждой пересборке мигало бы.
    private let glassBackground = GlassPanelBackground()
    private var builtStack: NSView?

    static let panelWidth: CGFloat = 360

    init(state: QuickPanelState) {
        self.state = state
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        rebuildContent()
    }

    // MARK: - Показ / скрытие

    func toggle(relativeTo button: NSStatusBarButton, state: QuickPanelState) {
        if isVisible {
            close()
        } else {
            show(relativeTo: button, state: state)
        }
    }

    func show(relativeTo button: NSStatusBarButton, state: QuickPanelState) {
        apply(state: state)
        layoutIfNeeded()
        guard let buttonWindow = button.window, let screen = buttonWindow.screen else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var x = buttonFrame.midX - frame.width / 2
        x = min(max(x, screen.visibleFrame.minX + 8),
                screen.visibleFrame.maxX - frame.width - 8)
        let y = buttonFrame.minY - frame.height - 6
        setFrameOrigin(NSPoint(x: x, y: y))
        orderFrontRegardless()
        waveView?.startAnimating()
        installOutsideMonitors()
    }

    override func close() {
        waveView?.stopAnimating()
        removeOutsideMonitors()
        super.close()
    }

    /// Панель не становится ключевой: иначе «Вставить снова» увёл бы курсор
    /// из поля прямо перед вставкой. Поэтому нажатия приходят не ей, и Esc,
    /// как и клик мимо, видно только глобальному монитору. Живёт он, пока
    /// панель на экране, и отдаёт дальше один код клавиши.
    private func installOutsideMonitors() {
        removeOutsideMonitors()
        outsideMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.close() }
            },
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let keyCode = event.keyCode
                guard quickPanelCloses(onKeyCode: keyCode) else { return }
                Task { @MainActor in self?.outsideKeyPressed(keyCode) }
            },
        ].compactMap { $0 }
    }

    private func removeOutsideMonitors() {
        outsideMonitors.forEach(NSEvent.removeMonitor)
        outsideMonitors = []
    }

    func outsideKeyPressed(_ keyCode: UInt16) {
        if quickPanelCloses(onKeyCode: keyCode) { close() }
    }

    func apply(state: QuickPanelState) {
        self.state = state
        pendingRebuild?.cancel()
        pendingRebuild = nil
        // Клик по тумблеру паузы приходит сюда синхронно, из его же onToggle:
        // мгновенная пересборка подменяла тумблер на полпути, и ход снова
        // превращался в щелчок. Новое состояние уже записано — показываем
        // его, когда ручка доедет.
        if SDToggle.movingKnobs > 0 {
            let rebuild = DispatchWorkItem { [weak self] in
                self?.pendingRebuild = nil
                self?.rebuildContent()
            }
            pendingRebuild = rebuild
            DispatchQueue.main.asyncAfter(deadline: .now() + SDToggle.knobDuration,
                                          execute: rebuild)
            return
        }
        rebuildContent()
    }

    func t(_ russian: String, _ english: String) -> String {
        localizedText(russian, english, language: state.interfaceLanguage)
    }

    // MARK: - Сборка контента

    func rebuildContent() {
        // Стекло: размытие под окном + бумага с прозрачностью (CapsuleGlass.swift).
        let container = glassBackground
        builtStack?.removeFromSuperview()

        contentStack.subviews.forEach { $0.removeFromSuperview() }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(headerRow())
        stack.addArrangedSubview(hairline())
        stack.addArrangedSubview(languageRow())
        stack.addArrangedSubview(microphoneRow())
        stack.addArrangedSubview(hairline())
        stack.addArrangedSubview(recentHeader())
        // Макет: блок записей с полем 4px 6px 6px, ряды со скруглением 8.
        let recentBlock = NSStackView()
        recentBlock.orientation = .vertical
        recentBlock.alignment = .leading
        recentBlock.spacing = 0
        recentBlock.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 6, right: 6)
        // Сколько записей показывать, решает настройка «Недавнее в панели
        // меню-бара» (1/5/10): список приходит уже обрезанным по ней. Жёсткий
        // prefix(3) делал пилюли 1/5/10 враньём — они управляли только
        // подменю старого меню.
        for entry in state.recent {
            let row = recentRow(entry)
            recentBlock.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentBlock.widthAnchor,
                                       constant: -12).isActive = true
        }
        if state.recent.isEmpty {
            recentBlock.addArrangedSubview(emptyRecentRow())
        }
        stack.addArrangedSubview(recentBlock)
        // Итога дня здесь нет: панель открывают ради паузы, микрофона и
        // недавнего, а счёт слов живёт на «Сегодня» и в «Статистике» окна.
        // Строка версии — только когда есть что ставить. Ручная проверка
        // живёт в «Тонкой настройке»: в панели она была пятой кнопкой ради действия,
        // которое делается раз в месяц, если вообще делается.
        if state.availableUpdateVersion != nil {
            stack.addArrangedSubview(hairline(inset: 0))
            stack.addArrangedSubview(updateRow())
        }
        stack.addArrangedSubview(footerRow())

        container.addSubview(stack)
        builtStack = stack
        NSLayoutConstraint.activate([
            // Жёсткая ширина: без неё длинная запись в «Недавнем»
            // продавливает fitting-ширину, и окно разъезжается на весь экран.
            stack.widthAnchor.constraint(equalToConstant: Self.panelWidth),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        for view in stack.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }

        if contentView !== container { contentView = container }
        let height = stack.fittingSize.height
        setContentSize(NSSize(width: Self.panelWidth, height: height))
        // Тень окна строится по непрозрачным пикселям: после смены высоты и
        // скругления её надо пересчитать, иначе под углами висит старая.
        invalidateShadow()
    }

    private func hairline(inset: CGFloat = 16) -> NSView {
        let line = SDHairlineView()
        line.translatesAutoresizingMaskIntoConstraints = false
        let wrapper = NSView()
        wrapper.addSubview(line)
        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 1),
            line.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: inset),
            line.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -inset),
            line.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
        return wrapper
    }

    func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor, mono: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = mono
            ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        // Текст обязан обрезаться, а не распирать панель.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    // MARK: - Действия

    @objc func microphoneChanged(_ sender: NSPopUpButton) {
        let uid = (sender.selectedItem?.representedObject as? String) ?? ""
        quickDelegate?.quickPanelDidSelectInputDevice(uid: uid)
    }

    @objc func copyRecentClicked(_ sender: NSButton) {
        guard let text = sender.cell?.representedObject as? String else { return }
        quickDelegate?.quickPanelDidCopyRecent(text: text)
        confirmCopy(on: sender)
    }

    /// Копирование — единственное действие панели, которое ничего не меняет
    /// на экране: окно остаётся открытым, текст уходит в буфер молча, и
    /// человеку неоткуда узнать, сработало ли. Кнопка отвечает за себя сама.
    private func confirmCopy(on button: NSButton) {
        copyResetWorkItem?.cancel()
        let originalTitle = t("Скопировать", "Copy")
        button.title = t("Скопировано", "Copied")
        button.contentTintColor = SD.C.positive
        let reset = DispatchWorkItem { [weak button] in
            guard let button else { return }
            button.title = originalTitle
            button.contentTintColor = SD.C.ink
        }
        copyResetWorkItem = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: reset)
    }

    @objc func pasteRecentClicked(_ sender: NSButton) {
        guard let text = sender.cell?.representedObject as? String else { return }
        close()
        quickDelegate?.quickPanelDidPasteRecent(text: text)
    }

    @objc func settingsClicked() {
        close()
        quickDelegate?.quickPanelOpenSettings()
    }

    @objc func languagesClicked() {
        close()
        quickDelegate?.quickPanelOpenLanguages()
    }

    @objc func historyClicked() {
        close()
        quickDelegate?.quickPanelOpenHistory()
    }

    @objc func quitClicked() {
        close()
        quickDelegate?.quickPanelQuit()
    }
}

/// Оценка числа слов по символам: в хранилище статистики только
/// characterCount. 5.8 символа на слово — среднее для русского с
/// пробелами; для честности везде показывается как оценка.
func approximateWordCount(characters: Int) -> Int {
    max(0, Int((Double(characters) / 5.8).rounded()))
}
