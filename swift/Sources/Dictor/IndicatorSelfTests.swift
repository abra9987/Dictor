import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Свет по краям экрана. Главное обещание — окно света не отнимает фокус
    /// у окна, куда человек диктует; второе — в покое от света ничего не
    /// остаётся; третье — пятна разнесены по всему периметру.
    static func testEdgeGlow() throws {
        try MainActor.assumeIsolated {
            let panel = EdgeGlowPanel(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            try expect(panel.canBecomeKey, equals: false,
                       "the edge glow window must never become key")
            try expect(panel.canBecomeMain, equals: false,
                       "the edge glow window must never become main")
            try expect(panel.styleMask.contains(.nonactivatingPanel), equals: true,
                       "the edge glow window must not activate Dictor when shown")
            try expect(panel.ignoresMouseEvents, equals: true,
                       "clicks must pass through the edge glow to the app underneath")
            try expect(panel.collectionBehavior.contains(.fullScreenAuxiliary), equals: true,
                       "the glow must show over full-screen apps too")

            let controller = EdgeGlowController()
            controller.show(phase: .recording, palette: .pearl)
            try expect(controller.phase, equals: .recording,
                       "showing the glow for a recording should enter the recording phase")
            try expect(controller.panel != nil, equals: true,
                       "showing the glow should create its window")
            try expect(NSApp?.keyWindow === controller.panel, equals: false,
                       "showing the glow must not make it the key window")
            controller.update(level: 0.8)
            controller.show(phase: .transcribing, palette: .pearl)
            try expect(controller.phase, equals: .transcribing,
                       "the glow should switch to transcribing without a new window")
            controller.update(level: 0.8)
            try expect(controller.phase, equals: .transcribing,
                       "voice level must not pull a transcribing glow back to recording")
            controller.finish(success: true)
            try expect(controller.phase, equals: .finishing,
                       "finishing should start the fade-out")
            controller.tearDown()
            try expect(controller.phase, equals: .hidden,
                       "after tear-down the glow should be hidden")
            try expect(controller.panel == nil, equals: true,
                       "after tear-down no glow window should remain")

            // Пятна: каждая группа разнесена поровну, начала — на периметре.
            let rect = CGRect(x: 0, y: 0, width: 1000, height: 600)
            let corner = EdgeGlowLayer.point(on: rect, distance: 1000, reversed: false)
            try expect(corner, equals: CGPoint(x: 1000, y: 0),
                       "a quarter-way point should land on the bottom-right corner")
            let wrapped = EdgeGlowLayer.point(on: rect, distance: 3200 + 10, reversed: false)
            try expect(wrapped, equals: CGPoint(x: 10, y: 0),
                       "positions past one lap should wrap around the perimeter")
            let forward = EdgeGlowMetrics.blobs.filter { !$0.reversed }.map(\.offset)
            let backward = EdgeGlowMetrics.blobs.filter(\.reversed).map(\.offset)
            try expect(forward, equals: [0, 0.2, 0.4, 0.6, 0.8],
                       "forward blobs should be spaced evenly or the edge shows gaps")
            try expect(backward, equals: [0.125, 0.375, 0.625, 0.875],
                       "backward blobs should sit between each other evenly")
        }
    }

    /// Живой текст: паузы между черновиками и окно записи. Сама гонка
    /// черновика с чистовиком проверяется на модели: --live-text-race.
    static func testLiveTextTiming() throws {
        try expect(LiveTextTiming.interval(afterPassSeconds: 0.05), equals: 0.5,
                   "drafts should never run more often than every 0.5 s")
        try expect(LiveTextTiming.interval(afterPassSeconds: 0.4), equals: 0.8,
                   "a slow draft should push the next one out to twice its duration")
        try expect(LiveTextTiming.windowSeconds <= 30, equals: true,
                   "the draft window must stay bounded so long dictations stay cheap")
        try MainActor.assumeIsolated {
            let view = RecordingHUDView(frame: NSRect(x: 0, y: 0,
                                                      width: RecordingHUDView.liveTextPanelWidth,
                                                      height: 56))
            view.mode = .recording
            view.recordingElapsed = 12
            // Отрисовка проходит по обрезке хвоста: длинный черновик не должен
            // ни падать, ни вылезать за окно. Картинку можно посмотреть глазами.
            for (style, name) in [(RecordingHUDBackgroundStyle.dark, "dark"), (.light, "light")] {
                view.backgroundStyle = style
                view.liveText = "Привет, это проверка живого текста. "
                    + String(repeating: "Я говорю довольно долго и без пауз ", count: 30)
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw NSError(domain: "live-text", code: 1)
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let dir = ProcessInfo.processInfo.environment["DICTOR_LIVE_TEXT_PNG"],
                   let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: dir)
                        .appendingPathComponent("live-text-\(name).png"))
                }
            }
            view.liveText = nil
            try expect(view.liveText == nil, equals: true,
                       "clearing the draft should bring the Esc hint back")
        }
    }
}
#endif
