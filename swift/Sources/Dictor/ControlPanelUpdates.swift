import AppKit

extension DictorControlPanelApp {
    /// Версия и проверка обновлений. Ни того, ни другого в интерфейсе не было:
    /// номер версии человек мог узнать только из «О программе» в меню-баре, а
    /// проверить обновления вручную — никак, оставалось ждать автоматической
    /// проверки раз в шесть часов. Для приложения, которое обновляет себя само
    /// и не лежит в App Store, это две вещи, которые спрашивают первыми.
    func versionRow() -> NSView {
        let version = monoValueLabel("v\(currentBundleVersion())")
        let button: NSButton
        let subtitle: String

        switch updateState {
        case .notChecked:
            subtitle = settings.checkForUpdates
                ? t("Проверка ещё не выполнялась", "No check has run yet")
                : t("Автопроверка выключена", "Automatic checks are off")
            button = panelButton(t("Проверить", "Check"),
                                 action: #selector(updateRowButtonClicked(_:)))
        case .checking:
            subtitle = t("Проверяю обновления…", "Checking for updates…")
            button = panelButton(t("Проверить", "Check"),
                                 action: #selector(updateRowButtonClicked(_:)),
                                 enabled: false)
        case .upToDate:
            subtitle = t("Установлена последняя версия", "This is the latest version")
            button = panelButton(t("Проверить", "Check"),
                                 action: #selector(updateRowButtonClicked(_:)))
        case .available(let release):
            subtitle = t("Доступна версия \(release.version) — скачается, проверится и установится",
                         "Version \(release.version) is available — it downloads, verifies and installs")
            button = panelButton(t("Обновить", "Update"),
                                 action: #selector(updateRowButtonClicked(_:)))
        case .preparing(let target, let phase):
            subtitle = "\(t("Обновляю до", "Updating to")) \(target): \(phase)"
            button = panelButton(t("Обновить", "Update"),
                                 action: #selector(updateRowButtonClicked(_:)),
                                 enabled: false)
        case .checkFailed(let reason):
            subtitle = reason
            button = panelButton(t("Повторить", "Retry"),
                                 action: #selector(updateRowButtonClicked(_:)))
        case .failed:
            // Причина — вверху страницы, под шапкой.
            subtitle = t("Последнее обновление не удалось", "The last update failed")
            button = panelButton(t("Повторить", "Retry"),
                                 action: #selector(updateRowButtonClicked(_:)))
        }
        button.controlSize = .small

        let control = NSStackView(views: [version, button])
        control.orientation = .horizontal
        control.alignment = .centerY
        control.spacing = 10

        return SDRowView(title: t("Версия", "Version"),
                         subtitle: subtitle,
                         control: control,
                         style: .card)
    }

    /// Обновление в шапке настроек; nil — сказать нечего.
    func updateNotice() -> NSView? {
        let text: String
        var action: String?
        switch updateState {
        // Сорвавшаяся проверка — не новость для шапки: окно проверяет само,
        // и без сети там стояло бы «Обновление не удалось», хотя человек
        // ничего не обновлял. Причина — в строке «Версия».
        case .notChecked, .checking, .upToDate, .checkFailed:
            return nil
        case .available(let release):
            text = t("Доступна версия \(release.version)", "Version \(release.version) is available")
            action = t("Обновить", "Update")
        case .preparing(let target, let phase):
            text = "\(t("Обновляю до", "Updating to")) \(target): \(phase)"
        case .failed:
            text = t("Обновление не удалось", "The update failed")
            action = t("Повторить", "Retry")
        }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = SD.C.ink
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let notice = NSStackView(views: [label])
        notice.spacing = 10
        if let action {
            let button = panelButton(action, action: #selector(updateRowButtonClicked(_:)))
            button.controlSize = .small
            notice.addArrangedSubview(button)
        }
        return notice
    }

    @objc private func updateRowButtonClicked(_ sender: NSButton) {
        switch updateState {
        case .available(let release):
            beginInAppUpdate(for: release)
        case .checking, .preparing:
            return
        case .notChecked, .upToDate, .checkFailed, .failed:
            checkForUpdates()
        }
    }

    /// `source` попадает в диагностику («последняя проверка: вручную / сама»).
    /// Окно при открытии проверяет само — это не нажатие человека.
    func checkForUpdates(source: UpdateCheckSource = .manual) {
        updateTask?.cancel()
        updateState = .checking
        refresh(force: true)
        updateTask = Task { [weak self] in
            let outcome = await UpdateCheck.fetchLatest()
            guard !Task.isCancelled, let self else { return }
            self.updateTask = nil
            switch outcome {
            case .success(let release):
                self.settings.lastUpdateCheckAt = Date()
                self.settings.lastUpdateCheckSource = source
                self.settings.lastUpdateCheckVersion = release.version
                if isNewer(release.version, than: currentBundleVersion()) {
                    self.settings.lastUpdateCheckResult = .available
                    self.updateState = .available(release)
                } else {
                    self.settings.lastUpdateCheckResult = .upToDate
                    self.updateState = .upToDate(currentBundleVersion())
                }
            case .failure(let failure):
                self.settings.lastUpdateCheckAt = Date()
                self.settings.lastUpdateCheckSource = source
                self.settings.lastUpdateCheckResult = .failed
                self.updateState = self.stateAfterFailedCheck(failure)
            }
            self.lastRenderFingerprint = ""
            self.refresh(force: true)
        }
    }

    /// Установка из окна. Путь тот же, что у «Update now…» в меню-баре, —
    /// `installPreparedDictorUpdate`; отличается только тем, что ход работы
    /// видно прямо в строке настроек, а не в пункте меню.
    private func beginInAppUpdate(for release: DictorRelease) {
        guard updateTask == nil else { return }
        let version = release.version
        log("update: installing v\(version) from the window")
        updateState = .preparing(
            version: version,
            phase: t("получаю манифест…", "fetching the manifest…"))
        refresh(force: true)
        updateTask = Task { [weak self] in
            guard let self else { return }
            let downloading = UpdateDownloadProgressGate()
            defer { downloading.close() }
            do {
                let manifest = try await DictorUpdateInstaller.fetchManifest(
                    expectedVersion: version)
                guard !Task.isCancelled else { return }
                self.updateState = .preparing(
                    version: version,
                    phase: self.t("скачиваю…", "downloading…"))
                self.refresh(force: true)
                let prepared = try await DictorUpdateInstaller.prepare(manifest: manifest) {
                    [weak self] progress in
                    Task { @MainActor in
                        guard let self, downloading.isOpen else { return }
                        let phase = updateDownloadPhaseText(progress, language: self.language,
                                                            capitalized: false)
                        guard self.updateState != .preparing(version: version, phase: phase)
                        else { return }
                        self.updateState = .preparing(version: version, phase: phase)
                        self.refresh(force: true)
                    }
                }
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: prepared.workDirectory)
                    return
                }
                downloading.close()
                // Скрипт ждёт смерти этого процесса, чтобы подменить бандл.
                // Уходим с дороги сразу после запуска.
                try await installPreparedDictorUpdate(
                    prepared, language: self.language,
                    mayStart: { updateMayStart(service: AgentRuntimeStateStore.read()) },
                    onWaiting: {
                        self.updateState = .preparing(version: version, phase: updateWaitingPhaseText(
                            language: self.language, capitalized: false))
                        self.refresh(force: true)
                    })
                self.updateState = .preparing(
                    version: version,
                    phase: self.t("архив проверен, ставлю…",
                                  "archive verified, installing…"))
                self.refresh(force: true)
                self.updateTask = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    NSApp.terminate(nil)
                }
            } catch is CancellationError {
                // Окно закрывается — это не сбой обновления, показывать нечего.
                log("update: install of v\(version) cancelled")
                self.updateTask = nil
            } catch {
                self.updateTask = nil
                log("update: install of v\(version) failed: \(error)")
                let message = (error as? DictorUpdateInstallerError)?
                    .message(language: self.language) ?? error.localizedDescription
                self.updateState = .failed(message)
                self.lastRenderFingerprint = ""
                self.refresh(force: true)
            }
        }
    }

    func stateAfterFailedCheck(_ failure: UpdateCheckFailure) -> ControlPanelUpdateState {
        .checkFailed(localizedUpdateFailure(failure))
    }

    private func localizedUpdateFailure(_ failure: UpdateCheckFailure) -> String {
        guard language == .russian else { return manualUpdateCheckFailureText(failure) }
        switch failure {
        case .network:
            return "Не удалось связаться с сервером обновлений. Проверьте интернет и повторите попытку."
        case .httpStatus(let code):
            return "Сервер обновлений вернул ошибку HTTP \(code). Повторите попытку позже."
        case .unexpectedResponse:
            return "Сервер обновлений вернул ответ, который Dictor не смог проверить."
        }
    }
}
