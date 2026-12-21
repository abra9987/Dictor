import AppKit

/// Шаг «Языки»: предложены языки этого Mac, остальные раскрываются списком.
/// Настройка пишется по «Продолжить», а не на каждый клик: пропустивший
/// первый запуск остаётся на «Авто».
@MainActor
final class OnboardingLanguagesStepView: OnboardingStepView {
    private let editor: LanguageEditorView

    override init(language: InterfaceLanguage, actions: OnboardingPageActions?) {
        let current = Settings.shared.dictationLanguage
        let selection = current.isAuto ? .suggested() : current
        editor = LanguageEditorView(selection: selection, state: LanguageEditorState(selection: selection),
                                    interfaceLanguage: language)
        super.init(language: language, actions: actions)

        setHead(title: t("На каких языках вы диктуете?", "Which languages do you dictate in?"),
                subtitle: t("Мы отметили языки этого Mac. Лишние снимите, недостающие добавьте.",
                            "The languages of this Mac are ticked. Untick what you don't need, add what is missing."))
        bodyStack.addArrangedSubview(editor)

        setFoot(note: t("Языки можно поменять в настройках", "You can change this later in settings"),
                button: onboardingButton(t("Продолжить", "Continue"),
                                         target: self, action: #selector(continueTapped)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func continueTapped() {
        actions?.onboardingLanguagesChosen(editor.selection)
    }
}
