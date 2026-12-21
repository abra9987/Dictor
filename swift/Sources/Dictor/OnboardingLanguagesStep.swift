import AppKit

/// Шаг «Языки»: предложены языки этого Mac, остальные добавляются из меню.
/// Настройка пишется по «Продолжить», а не на каждый клик: пропустивший
/// первый запуск остаётся на «Авто».
@MainActor
final class OnboardingLanguagesStepView: OnboardingStepView {
    private let chips: LanguageChipsView
    private let effect = NSTextField(wrappingLabelWithString: "")

    override init(language: InterfaceLanguage, actions: OnboardingPageActions?) {
        let current = Settings.shared.dictationLanguage
        chips = LanguageChipsView(selection: current.isAuto ? .suggested() : current,
                                  interfaceLanguage: language, maxWidth: 520, trailing: false)
        super.init(language: language, actions: actions)

        setHead(title: t("На каких языках вы диктуете?", "Which languages do you dictate in?"),
                subtitle: t("Мы взяли языки этого Mac. Лишний уберите, недостающий добавьте.",
                            "These are the languages of this Mac. Remove what you don't need, add what is missing."))
        bodyStack.addArrangedSubview(chips)
        effect.font = .systemFont(ofSize: 12.5)
        effect.textColor = SD.C.graphite
        bodyStack.addArrangedSubview(effect)
        effect.widthAnchor.constraint(lessThanOrEqualToConstant: 520).isActive = true
        chips.onChange = { [weak self] _ in self?.showEffect() }
        showEffect()

        setFoot(note: t("Языки можно поменять в настройках", "You can change this later in settings"),
                button: onboardingButton(t("Продолжить", "Continue"),
                                         target: self, action: #selector(continueTapped)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func showEffect() {
        effect.stringValue = chips.selection.effectNote(language)
    }

    @objc private func continueTapped() {
        actions?.onboardingLanguagesChosen(chips.selection)
    }
}
