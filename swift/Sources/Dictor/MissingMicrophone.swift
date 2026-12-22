import AudioToolbox
import CoreAudio
import Foundation

// MARK: - Ни одного микрофона
//
// У Mac mini своего микрофона нет. Стоит отключить камеру или убрать наушники
// в кейс — и CoreAudio отдаёт движку пустышку «44,1 кГц, 2 канала», запуск
// падает с -10868, а человек видел «Служба не запустилась» и совет
// перезапустить coreaudiod. Совет уводил в сторону: перезагрузка не вставит
// камеру обратно. Здесь — всё, что превращает этот случай в «Нет микрофона»
// и возвращает диктовку, как только микрофон появится.

/// Значение `AgentRuntimeState.failureReason`: окно — отдельный процесс и
/// узнаёт причину сбоя только отсюда. Статус при этом остаётся `"error"`,
/// чтобы окно прошлой версии с новой службой показало обычную ошибку, а не
/// застряло в «запускается».
let AGENT_FAILURE_REASON_NO_MICROPHONE = "no_microphone"

/// Сколько ждать после смены списка устройств. Bluetooth-наушники попадают в
/// список раньше, чем готовы отдавать звук, — запуск сразу же снова упал бы.
let AUDIO_INPUT_DEVICES_SETTLE_SECONDS: TimeInterval = 1.5

/// Классифицируем после неудачной попытки, а не воротами перед ней: пустой
/// список бывает и при сбое самого запроса к CoreAudio, и такой сбой не
/// должен мешать запуску, который мог бы пройти.
func isMissingAudioInputFailure(stage: StartupFailureStage,
                                inputDevices: [AudioInputDevice]) -> Bool {
    stage == .audioInput && inputDevices.isEmpty
}

/// Повторы запуска звука ждут, что CoreAudio одумается. Без устройства ждать
/// нечего — четыре попытки за 13 секунд только откладывали понятный ответ.
func shouldRetryAudioStartup(inputDevices: [AudioInputDevice]) -> Bool {
    !inputDevices.isEmpty
}

/// Спрашивать ли список устройств после неудачного нажатия. CoreAudio не
/// ответил в срок — тот же вопрос с главного потока повис бы вместе с ним, и
/// отпускание клавиши ждало бы. Вход тогда поднимет страж записи.
func startFailureMayMeanNoMicrophone(_ error: Error) -> Bool {
    (error as? AudioInputOpenError) != .stillOpening
}

/// Подробность для меню и диагностики — по-английски, как и
/// остальные протокольные строки сбоя. Человеку окно показывает перевод из
/// `serviceStatusPresentation(.noMicrophone)`.
let NO_MICROPHONE_FAILURE_DETAIL = """
No microphone is connected to this Mac. Connect a microphone, a headset or a \
webcam with a microphone — Dictor starts audio input on its own as soon as one appears.
"""

/// Капсула при нажатии клавиши, когда служба готова, а микрофон пропал уже
/// после запуска: наушники убрали в кейс. Раньше был только звук ошибки.
func noMicrophoneDictationMessage(language: InterfaceLanguage) -> String {
    localizedText("Нет микрофона — подключите его или наушники",
                  "No microphone — connect one or a headset",
                  language: language)
}

/// Как окно читает состояние `"error"` из файла службы.
func serviceStatusForErrorState(failureReason: String?) -> ServiceStatusKind {
    failureReason == AGENT_FAILURE_REASON_NO_MICROPHONE ? .noMicrophone : .failed
}

/// Стоит ли вообще спрашивать CoreAudio о списке устройств. Перечисление
/// при переключении Bluetooth блокирует на секунды, а уведомление о смене
/// списка приходит на каждое подключение наушников — раньше список читался
/// на главном потоке всегда, даже когда служба здорова и ответ не нужен.
func inputDevicesChangeMayNeedRestart(failureIsAudioInput: Bool,
                                      hasStartupTask: Bool,
                                      isTerminating: Bool) -> Bool {
    failureIsAudioInput && !hasStartupTask && !isTerminating
}

/// Перезапускать ли службу после смены списка устройств.
///
/// Из сбоя «нет микрофона» — как только вход появился. Из другого сбоя
/// звука (попытки запуска кончились, пока наушники переключались) — когда
/// набор входов стал не тем, при котором запуск не удался: раньше служба
/// оставалась в ошибке до ручного «Повторить», хотя устройство уже было
/// готово. Тот же набор не перезапускает: иначе неудачный запуск, сам
/// шевелящий список, гонял бы службу по кругу. Сбои модели и перехвата
/// клавиш новым устройством не лечатся (`audioFailureDeviceUIDs == nil`).
/// Такой повтор заново проходит весь запуск вместе с моделью, поэтому их
/// не больше `AUDIO_FAILURE_DEVICE_CHANGE_MAX_RETRIES` подряд: дальше —
/// «Повторить» руками, как раньше.
func shouldRestartAfterInputDevicesChanged(failureIsMissingInput: Bool,
                                           audioFailureDeviceUIDs: Set<String>? = nil,
                                           audioFailureRetriesUsed: Int = 0,
                                           hasStartupTask: Bool,
                                           isTerminating: Bool,
                                           inputDevices: [AudioInputDevice]) -> Bool {
    guard !hasStartupTask, !isTerminating, !inputDevices.isEmpty else { return false }
    if failureIsMissingInput { return true }
    guard let audioFailureDeviceUIDs,
          audioFailureRetriesUsed < AUDIO_FAILURE_DEVICE_CHANGE_MAX_RETRIES else { return false }
    return Set(inputDevices.map(\.uid)) != audioFailureDeviceUIDs
}

let AUDIO_FAILURE_DEVICE_CHANGE_MAX_RETRIES = 3

/// Строка для диагностики: какие входы видит CoreAudio прямо сейчас. В отчёте
/// папы её не хватило — «нет ни одного входа» пришлось выяснять по SSH.
func inputDevicesDiagnosticsLine(_ devices: [AudioInputDevice]) -> String {
    devices.isEmpty
        ? "- Input devices: none"
        : "- Input devices: " + devices.map(\.name).joined(separator: ", ")
}

/// Следит за списком аудиоустройств и сообщает о смене один раз, когда
/// список успокоился. Колбэк — на главном потоке.
final class AudioInputDeviceWatcher {
    private let onChange: () -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private var pending: DispatchWorkItem?
    private var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                      mScope: kAudioObjectPropertyScopeGlobal,
                                                      mElement: kAudioObjectPropertyElementMain)

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    @discardableResult
    func start() -> Bool {
        guard listener == nil else { return true }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleChange()
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                         &address, DispatchQueue.main, block)
        guard status == noErr else {
            log("AudioInputDeviceWatcher: listener install failed (OSStatus \(status))")
            return false
        }
        listener = block
        return true
    }

    func stop() {
        pending?.cancel()
        pending = nil
        guard let listener else { return }
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                               &address, DispatchQueue.main, listener)
        self.listener = nil
    }

    private func scheduleChange() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.onChange()
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + AUDIO_INPUT_DEVICES_SETTLE_SECONDS,
                                      execute: item)
    }
}

// MARK: - Самотест

// Самотесты собираются только в отладочной сборке — как и весь SelfTests.swift.
#if DEBUG
extension DictorSelfTest {
    /// Цепочка целиком: пустой список входов → без повторов → сбой с
    /// причиной → файл службы → окно и панель → человеческий заголовок.
    /// Достижимость — через те же функции, что зовут служба и окно.
    static func testMissingMicrophone() throws {
        let microphone = AudioInputDevice(id: 42, uid: "probe-mic", name: "AirPods")

        // Классификация и повторы.
        // На этом держится автозапуск при подключении микрофона: перед
        // перечислением устройств обработчик смотрит на стадию сбоя, и
        // «нет микрофона» с другой стадией до перезапуска бы не дошло.
        try expect(isMissingAudioInputFailure(stage: .speechModel, inputDevices: []), equals: false,
                   "«no microphone» is only ever an audio-input failure")
        try expect(isMissingAudioInputFailure(stage: .hotkeyListener, inputDevices: []), equals: false,
                   "«no microphone» is only ever an audio-input failure")
        try expect(isMissingAudioInputFailure(stage: .audioInput, inputDevices: []), equals: true,
                   "an audio failure with no inputs at all is the no-microphone case")
        try expect(isMissingAudioInputFailure(stage: .audioInput, inputDevices: [microphone]),
                   equals: false,
                   "with a microphone present the failure is CoreAudio's, not a missing device")
        try expect(isMissingAudioInputFailure(stage: .speechModel, inputDevices: []), equals: false,
                   "a speech model failure is never blamed on the microphone")
        try expect(shouldRetryAudioStartup(inputDevices: []), equals: false,
                   "retrying without any input only delays the answer")
        try expect(shouldRetryAudioStartup(inputDevices: [microphone]), equals: true,
                   "a present device keeps the CoreAudio retries")

        // Нажатие, на котором вход не открылся.
        try expect(startFailureMayMeanNoMicrophone(AudioInputOpenError.stillOpening), equals: false,
                   "CoreAudio that just ran out its deadline is not asked again on the main thread")
        try expect(startFailureMayMeanNoMicrophone(AudioInputOpenError.noInput), equals: true,
                   "no input at all must still reach the «no microphone» message")
        try expect(startFailureMayMeanNoMicrophone(NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868)),
                   equals: true, "-10868 is what a Mac without a microphone answers")

        // Автозапуск при подключении.
        try expect(shouldRestartAfterInputDevicesChanged(failureIsMissingInput: true,
                                                         hasStartupTask: false,
                                                         isTerminating: false,
                                                         inputDevices: [microphone]),
                   equals: true, "a connected microphone must restart the service on its own")
        try expect(shouldRestartAfterInputDevicesChanged(failureIsMissingInput: true,
                                                         hasStartupTask: false,
                                                         isTerminating: false,
                                                         inputDevices: []),
                   equals: false, "a device list that is still empty must not restart anything")
        try expect(shouldRestartAfterInputDevicesChanged(failureIsMissingInput: false,
                                                         hasStartupTask: false,
                                                         isTerminating: false,
                                                         inputDevices: [microphone]),
                   equals: false, "other failures are not cured by a new device")
        try expect(shouldRestartAfterInputDevicesChanged(failureIsMissingInput: true,
                                                         hasStartupTask: true,
                                                         isTerminating: false,
                                                         inputDevices: [microphone]),
                   equals: false, "a restart on top of a running startup would cut it short")

        // Сбой звука при живых устройствах: набор входов изменился —
        // повторяем сами; тот же набор — ждём, иначе круг.
        let headset = AudioInputDevice(id: 77, uid: "bt-headset", name: "Наушники")
        try expect(shouldRestartAfterInputDevicesChanged(failureIsMissingInput: false,
                                                         audioFailureDeviceUIDs: [microphone.uid],
                                                         hasStartupTask: false,
                                                         isTerminating: false,
                                                         inputDevices: [microphone, headset]),
                   equals: true, "a new input after an audio failure must retry on its own")
        try expect(shouldRestartAfterInputDevicesChanged(failureIsMissingInput: false,
                                                         audioFailureDeviceUIDs: [microphone.uid],
                                                         hasStartupTask: false,
                                                         isTerminating: false,
                                                         inputDevices: [microphone]),
                   equals: false, "the same inputs that already failed must not loop")
        try expect(shouldRestartAfterInputDevicesChanged(
                       failureIsMissingInput: false,
                       audioFailureDeviceUIDs: [microphone.uid],
                       audioFailureRetriesUsed: AUDIO_FAILURE_DEVICE_CHANGE_MAX_RETRIES,
                       hasStartupTask: false,
                       isTerminating: false,
                       inputDevices: [microphone, headset]),
                   equals: false, "a device list that keeps changing must not restart the service forever")
        try expect(inputDevicesChangeMayNeedRestart(failureIsAudioInput: false,
                                                    hasStartupTask: false,
                                                    isTerminating: false),
                   equals: false, "a healthy service must not even enumerate devices")
        try expect(inputDevicesChangeMayNeedRestart(failureIsAudioInput: true,
                                                    hasStartupTask: true,
                                                    isTerminating: false),
                   equals: false, "a running startup makes the answer useless")
        try expect(inputDevicesChangeMayNeedRestart(failureIsAudioInput: true,
                                                    hasStartupTask: false,
                                                    isTerminating: false),
                   equals: true, "an audio failure is the one case worth asking CoreAudio")

        // Слушатель устройств действительно встаёт в CoreAudio — иначе
        // автозапуск был бы написан и недостижим.
        let watcher = AudioInputDeviceWatcher {}
        try expect(watcher.start(), equals: true,
                   "the device-list listener must install in CoreAudio")
        watcher.stop()

        // Через файл службы до окна. Окно прошлой версии поле не знает, а
        // окно этой версии обязано понимать файл прошлой службы.
        var state = AgentRuntimeState(status: "error", detail: NO_MICROPHONE_FAILURE_DETAIL,
                                      updatedAt: 0, pid: 1, isReady: false, isRecording: false,
                                      isTranscribing: false, speechModelReady: true,
                                      missingPermissions: [], hotkeyName: "", triggerMode: "")
        state.failureReason = AGENT_FAILURE_REASON_NO_MICROPHONE
        let decoded = try JSONDecoder().decode(AgentRuntimeState.self,
                                               from: JSONEncoder().encode(state))
        try expect(serviceStatusForErrorState(failureReason: decoded.failureReason),
                   equals: .noMicrophone,
                   "the window must read «no microphone» from the service state file")
        try expect(serviceStatusForErrorState(failureReason: nil), equals: .failed,
                   "an error without a known reason stays the generic failure")
        let legacyJSON = Data("""
        {"status":"error","detail":"x","updatedAt":0,"pid":1,"isReady":false,
         "isRecording":false,"isTranscribing":false,"speechModelReady":true,
         "missingPermissions":[],"hotkeyName":"","triggerMode":""}
        """.utf8)
        let legacy = try JSONDecoder().decode(AgentRuntimeState.self, from: legacyJSON)
        try expect(legacy.failureReason, equals: nil,
                   "a state file from the previous service must still decode")

        // До человека: свой заголовок, без «Запустить», не «идёт работа».
        let russian = serviceStatusPresentation(.noMicrophone, language: .russian)
        try expect(russian.title, equals: "Нет микрофона",
                   "the window must name the cause instead of «the service didn't start»")
        try expect(russian.primaryAction, equals: nil,
                   "«Start» does not cure a missing device — connecting one does")
        try expect(serviceStatusPresentation(.noMicrophone, language: .english).title,
                   equals: "No microphone", "the English interface names the cause too")
        try expect(ServiceStatusKind.noMicrophone.isBusy, equals: false,
                   "waiting for a microphone is not work in progress")

        // Меню показывает ту же причину, а совет про
        // coreaudiod остаётся только для сбоя с живым устройством.
        let failure = StartupFailure(stage: .audioInput, detail: NO_MICROPHONE_FAILURE_DETAIL,
                                     isMissingAudioInput: true)
        let row = audioInputSetupRowState(isSpeechModelReady: true, isCoreRuntimeReady: false,
                                          isStartupInProgress: false, failure: failure)
        try expect(row.detail.contains("No microphone"), equals: true,
                   "the setup checklist must name the missing microphone")
        try expect(row.detail.contains("coreaudiod"), equals: false,
                   "no coreaudiod advice when there is simply no microphone")

        // Капсула при нажатии клавиши, когда микрофон пропал после запуска.
        try expect(noMicrophoneDictationMessage(language: .russian).hasPrefix("Нет микрофона"),
                   equals: true, "the hotkey press must say why nothing records")

        // Отчёт о проблеме: причина видна в теле письма и в диагностике.
        try expect(ProblemReport.serviceLine(state: decoded).contains(AGENT_FAILURE_REASON_NO_MICROPHONE),
                   equals: true, "the report e-mail must carry the failure reason")
        try expect(ProblemReport.serviceLine(state: nil), equals: "Service: not running",
                   "a report without a service says so")
        try expect(inputDevicesDiagnosticsLine([]), equals: "- Input devices: none",
                   "diagnostics must say plainly that there are no inputs")
        try expect(inputDevicesDiagnosticsLine([microphone]), equals: "- Input devices: AirPods",
                   "diagnostics list the inputs by name")
    }
}
#endif
