import XCTest

/// End-to-end smoke tests against the real app on an iPhone simulator.
final class VeloraUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launch()
    }

    func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        guard let dir = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
    func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[label].firstMatch
        XCTAssert(b.waitForExistence(timeout: 8), "no button '\(label)'", file: file, line: line)
        b.tap()
    }
    func openDemo() {
        if app.buttons["Get Started"].waitForExistence(timeout: 3) {
            tap("Get Started"); for _ in 0..<3 { tap("Continue") }
            tap("Open Demo Project")
        } else { tap("Open Demo") }
        XCTAssert(app.buttons["Export"].waitForExistence(timeout: 90), "editor did not open")
        Thread.sleep(forTimeInterval: 3)
    }
    func assertOnScreen(_ labels: [String], file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for l in labels {
            let b = app.buttons[l].firstMatch
            XCTAssert(b.exists && window.contains(b.frame), "'\(l)' is missing or off screen: \(b.exists ? "\(b.frame)" : "-")", file: file, line: line)
        }
    }

    func testToolDrawersOpenTheTappedTool() {
        openDemo()
        // The first presentation is the one that used to show Media regardless of the button.
        for tool in ["Effects", "Text", "Audio", "Transitions"] {
            tap(tool)
            XCTAssert(app.navigationBars[tool].waitForExistence(timeout: 5), "\(tool) button did not open \(tool)")
            shot("drawer-\(tool)")
            tap("Done")
            XCTAssert(app.navigationBars[tool].waitForNonExistence(timeout: 5))
        }
    }

    func testControlsFitInBothOrientations() {
        openDemo()
        let controls = ["Go to start", "Play", "Go to end", "Playback speed", "Full screen", "Split at playhead", "Snap", "Ripple", "Zoom in", "Export", "Back to projects"]
        shot("editor-portrait")
        assertOnScreen(controls + ["More"])
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        shot("editor-landscape")
        assertOnScreen(controls)
        XCUIDevice.shared.orientation = .portrait
    }

    func testExportAndSaveToPhotos() {
        openDemo()
        tap("Export"); shot("export-sheet")
        tap("Export video")
        XCTAssert(app.staticTexts["Export finished"].waitForExistence(timeout: 120))
        shot("export-done")
        tap("Share or save")
        let save = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Save Video'")).firstMatch
        XCTAssert(save.waitForExistence(timeout: 12), "Save Video is not offered")
        save.tap()
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = sb.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testEffectAppliesWithoutSelectingAClipFirst() {
        openDemo()
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        tap("Effects")
        tap("Shake")
        Thread.sleep(forTimeInterval: 2)
        shot("after-effect-tap")
        print("ALERT_EXISTS", app.alerts.firstMatch.exists, app.alerts.firstMatch.exists ? app.alerts.firstMatch.debugDescription : "")
        print("DRAWER_OPEN", app.navigationBars["Effects"].exists)
        if app.alerts.firstMatch.exists { return XCTFail("effect was refused with an alert") }
        tap("Done")
        XCTAssert(app.buttons["Undo"].isEnabled, "tapping an effect did nothing")
    }

    func testEveryEffectCanBeApplied() {
        // Tool sheets open at full height here, so reaching a tile is plain scrolling and never a sheet resize.
        app.terminate()
        app.launchArguments += ["-velora.uitest.fullSheets", "YES"]
        app.launch()
        openDemo()
        tap("Effects")
        let categories: [(String, [String])] = [
            ("Trending", ["Shake", "Zoom Pulse", "Flash", "Strobe", "Spin", "Blink", "Swing", "Split Screen 2", "Split Screen 4", "Split Screen 9", "Snow", "Rain", "Sparkles", "Confetti", "Bubbles", "Hearts", "Lens Flare", "Rainbow", "Disco Lights", "Thermal", "Night Vision", "Old TV", "Color Cycle", "Comic Dots", "Prism", "Echo"]),
            ("Generative", ["Noise Displace", "Feedback Trails", "Scanline Terrain", "Point Cloud", "LED Wall", "ASCII", "Contour Lines", "Slit Scan", "Pixel Stretch", "Liquid", "Ripple", "Tunnel", "Infinite Zoom", "Plasma", "Hologram", "Wireframe", "Dither", "Datamosh", "Twirl", "Glass Tiles", "Blob Particles", "Particle Flow", "Reaction Diffusion", "Fractal Clouds", "Color Ramp", "Slope Light", "Emboss", "Luma Blur", "Polar Warp", "Tile Array", "Displace Map", "Fireflies"]),
            ("Particles & Data", ["Particle Dissolve", "Blob", "Heavy Glitch", "Data Morph", "Data Scatter", "Gaussian Splat", "Point Cloud 3D", "RGB Wave", "RGB Trails", "Voxels", "Shatter", "Pixel Sort"]),
            ("Computer Vision", ["X-Ray", "Object Tracker", "Depth Map", "Optical Flow", "Feature Points", "Mesh Scan", "LiDAR Scan", "Security Cam", "Infrared", "Segmentation Map"]),
            ("Blender", ["Glare", "Tilt Shift", "Toon Outline"]),
            ("Adobe", ["Light Rays", "Turbulent Displace", "Find Edges", "Color Halftone", "Venetian Blinds", "Ball Action", "Bulge", "Tritone", "Oil Paint", "Cartoon", "Bevel Edges", "Photo Filter"]),
            ("VFX", ["Fire", "Smoke", "Lightning", "Explosion", "Shockwave", "Sparks", "Portal", "Force Field", "Energy Beam", "Muzzle Flash", "Fog", "Meteor Shower"]),
            ("Basic", ["Brightness", "Contrast", "Saturation", "Exposure", "Gamma", "Highlights", "Shadows", "Temperature", "Tint", "Vibrance", "Fade"]),
            ("Blur", ["Gaussian Blur", "Motion Blur", "Directional Blur", "Radial Blur", "Zoom Blur", "Background Blur"]),
            ("Cinematic", ["Film Grain", "Vignette", "Bloom", "Glow", "Chromatic Aberration", "Lens Distortion", "Light Leaks", "Film Scratches", "Letterbox", "Halation"]),
            ("Creative", ["Glitch", "RGB Split", "VHS", "Pixelation", "Mosaic", "Posterization", "Invert", "Duotone", "Sketch", "Edge Detection", "Neon Outline", "Kaleidoscope", "Mirror", "Fisheye", "Wave Distortion"]),
            ("Professional", ["Sharpen", "Noise Reduction", "Unsharp Mask", "Chroma Key", "Luma Key", "Color Replacement", "Selective Color"]),
        ]
        XCTAssertEqual(categories.reduce(0) { $0 + $1.1.count }, 156)
        let window = app.windows.firstMatch.frame
        func drag(_ from: CGPoint, _ to: CGPoint) {
            let o = app.coordinate(withNormalizedOffset: .zero)
            o.withOffset(CGVector(dx: from.x, dy: from.y)).press(forDuration: 0.05, thenDragTo: o.withOffset(CGVector(dx: to.x, dy: to.y)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        var n = 0
        for (index, (category, effects)) in categories.enumerated() {
            // A fresh sheet for each category: the tabs are at the top again and on screen.
            if index > 0 { tap("Done"); Thread.sleep(forTimeInterval: 1); tap("Effects") }
            let first = app.buttons["Styles"].firstMatch
            XCTAssert(first.waitForExistence(timeout: 8))
            Thread.sleep(forTimeInterval: 0.8)
            let y = first.frame.midY
            let tab = app.buttons[category].firstMatch
            var tries = 0
            while !(tab.exists && tab.frame.minX >= 0 && tab.frame.maxX <= window.maxX) && tries < 20 {
                drag(CGPoint(x: window.maxX * 0.8, y: y), CGPoint(x: window.maxX * 0.4, y: y)); tries += 1
            }
            tab.tap()
            XCTAssert(tab.wait(for: \.isSelected, toEqual: true, timeout: 5), "\(category) tab did not open")
            if category == "VFX" { Thread.sleep(forTimeInterval: 3); shot("effects-vfx") }
            for name in effects {
                // By identifier: some effect names are also buttons elsewhere (Ripple is a timeline toggle).
                let b = app.buttons["look-\(name)"].firstMatch
                var tries = 0
                // Position, not isHittable: XCTest reports visible tiles as not hittable after a tab switch.
                func visible() -> Bool { b.exists && b.frame.minY > 110 && b.frame.maxY < window.maxY - 30 }
                func press() { b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
                while !visible() && tries < 25 {
                    // Scroll toward the tile: it can be above as well as below.
                    let above = b.exists && b.frame.midY < window.midY
                    drag(CGPoint(x: window.midX, y: window.maxY * (above ? 0.6 : 0.9)), CGPoint(x: window.midX, y: window.maxY * (above ? 0.78 : 0.72))); tries += 1
                }
                if !visible() { shot("cant-reach"); print("CANT_REACH exists=\(b.exists) frame=\(b.exists ? b.frame : .zero) window=\(window)") }
                XCTAssert(visible(), "can't reach \(name)")
                press()
                XCTAssert(b.wait(for: \.isSelected, toEqual: true, timeout: 5), "\(name) did not turn on")
                XCTAssertFalse(app.alerts.firstMatch.exists, "\(name) raised an error")
                press()   // off again, so the effects don't stack up on one clip
                XCTAssert(b.wait(for: \.isSelected, toEqual: false, timeout: 5), "\(name) did not turn off")
                n += 1
                print("EFFECT_OK \(n) \(name)")
            }
        }
    }

    func testAnimationPresetCreatesAnEditableCurve() {
        openDemo()
        openTool("Animate")
        let pop = app.buttons["Pop"].firstMatch
        XCTAssert(pop.waitForExistence(timeout: 8))
        pop.tap()
        XCTAssertFalse(app.alerts.firstMatch.exists, "animation was refused")
        Thread.sleep(forTimeInterval: 1)
        shot("animate-panel")
        let curve = app.descendants(matching: .any)["Animation curve"].firstMatch
        var tries = 0
        let height = app.windows.firstMatch.frame.height
        while !(curve.exists && curve.isHittable && curve.frame.maxY < height - 40) && tries < 14 {
            let o = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.9))
            o.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.6)), withVelocity: .slow, thenHoldForDuration: 0.2)
            tries += 1
        }
        XCTAssert(curve.exists && curve.isHittable, "no curve in the graph editor after applying Pop")
        Thread.sleep(forTimeInterval: 1)
        shot("graph-editor")
    }

    func test3DObjectIsAddedOverTheVideo() {
        openDemo()
        openTool("3D")
        let torus = app.buttons["Torus"].firstMatch
        XCTAssert(torus.waitForExistence(timeout: 8))
        torus.tap()
        Thread.sleep(forTimeInterval: 2)
        shot("3d-panel")
        XCTAssertFalse(app.alerts.firstMatch.exists, "adding a 3D object raised an error")
        if app.navigationBars["3D"].exists { tap("Done") }
        Thread.sleep(forTimeInterval: 2)
        shot("3d-on-video")
        let clip = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Torus' AND label CONTAINS 'starts at'")).firstMatch
        XCTAssert(clip.waitForExistence(timeout: 8), "the 3D object is not on the timeline")
    }

    private func openSection(_ name: String) {
        if app.buttons["Get Started"].waitForExistence(timeout: 3) {
            tap("Get Started"); for _ in 0..<3 { tap("Continue") }
            tap("Import Media")
        }
        let tab = app.tabBars.buttons[name].firstMatch
        XCTAssert(tab.waitForExistence(timeout: 10), "no \(name) tab")
        tab.tap()
    }

    func testTemplatesShowPicturesAndOpenWithThem() {
        openSection("Templates")
        let card = app.buttons["Travel"].firstMatch
        XCTAssert(card.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        shot("templates")
        card.tap()
        XCTAssert(app.buttons["Export"].waitForExistence(timeout: 90), "the template did not open in the editor")
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Photo 1' AND label CONTAINS 'starts at'")).firstMatch
        XCTAssert(photo.waitForExistence(timeout: 15), "the template's photos are not on the timeline")
        Thread.sleep(forTimeInterval: 4)
        shot("template-open")
    }

    func testSettingsHasEditingAndExportOptions() {
        openSection("Settings")
        XCTAssert(app.staticTexts["Photo duration"].waitForExistence(timeout: 8))
        shot("settings")
        let reset = app.buttons["Reset settings"].firstMatch
        var tries = 0
        while !(reset.exists && reset.isHittable) && tries < 10 { app.swipeUp(velocity: .slow); tries += 1 }
        XCTAssert(reset.exists, "settings does not scroll to the end")
    }

    func testAddMusicAndSoundEffect() {
        openDemo()
        tap("Audio")
        tap("Add Sunny Day")
        Thread.sleep(forTimeInterval: 6)
        XCTAssertFalse(app.alerts.firstMatch.exists, "adding music raised an error")
        if app.navigationBars["Audio"].exists { shot("music-panel"); tap("Done") }
        let music = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sunny Day' AND label CONTAINS 'starts at'")).firstMatch
        XCTAssert(music.waitForExistence(timeout: 15), "music clip is not on the timeline")
        tap("Audio")
        let add = app.buttons["Add Pop"].firstMatch
        var tries = 0
        while !(add.exists && add.isHittable) && tries < 12 { app.swipeUp(velocity: .slow); tries += 1 }
        add.tap()
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(app.alerts.firstMatch.exists, "adding a sound effect raised an error")
        if app.navigationBars["Audio"].exists { tap("Done") }
        let pop = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Pop' AND label CONTAINS 'starts at'")).firstMatch
        XCTAssert(pop.waitForExistence(timeout: 15), "sound effect is not on the timeline")
    }

    func testStyleAppliesInOneTap() {
        openDemo()
        tap("Effects")
        tap("Styles")
        let style = app.buttons["Old Film"].firstMatch
        XCTAssert(style.waitForExistence(timeout: 8))
        style.tap()
        XCTAssert(style.wait(for: \.isSelected, toEqual: true, timeout: 5), "style did not turn on")
        Thread.sleep(forTimeInterval: 2)
        shot("styles")
        style.tap()
        XCTAssert(style.wait(for: \.isSelected, toEqual: false, timeout: 5), "style did not turn off")
    }

    /// The tool bar scrolls sideways on a phone; later tools start off screen.
    private func openTool(_ name: String) {
        let b = app.buttons[name].firstMatch
        XCTAssert(b.waitForExistence(timeout: 8))
        var tries = 0
        func onScreen() -> Bool { b.frame.minX >= 0 && b.frame.maxX < app.windows.firstMatch.frame.maxX }
        while !onScreen() && tries < 10 {
            let y = app.buttons["Media"].firstMatch.frame.midY / app.windows.firstMatch.frame.height
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: y)))
            tries += 1
        }
        b.tap()
    }

    func testFilterAppliesToTheVideoAfterAddingMusic() {
        openDemo()
        tap("Audio"); tap("Add Sunny Day")
        Thread.sleep(forTimeInterval: 6)
        if app.navigationBars["Audio"].exists { tap("Done") }
        openTool("Filters")
        let noir = app.buttons["Noir"].firstMatch
        XCTAssert(noir.waitForExistence(timeout: 8))
        noir.tap()
        Thread.sleep(forTimeInterval: 2); shot("filters")
        XCTAssertFalse(app.alerts.firstMatch.exists, "filter was refused")
        XCTAssert(noir.wait(for: \.isSelected, toEqual: true, timeout: 5), "filter did not go onto the video")
    }

    func testTextAddedAtTheEndLandsOnTheVideo() {
        openDemo()
        Thread.sleep(forTimeInterval: 4)   // let the player finish loading, or it resets the playhead
        tap("Go to end")
        Thread.sleep(forTimeInterval: 1)
        openTool("Text"); tap("Callout")
        Thread.sleep(forTimeInterval: 2)
        if app.navigationBars["Text"].exists { tap("Done") }
        Thread.sleep(forTimeInterval: 2)
        shot("text-at-end")
        let title = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Look here' AND label CONTAINS 'starts at'")).firstMatch
        XCTAssert(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Over Ember", "the title is not over any video")
    }

    func testAIToolWorksWhileATitleIsSelected() {
        openDemo()
        openTool("Text"); tap("Plain text")
        Thread.sleep(forTimeInterval: 2)
        if app.navigationBars["Text"].exists { tap("Done") }
        openTool("AI Tools")
        let b = app.buttons["Auto enhance color"].firstMatch
        XCTAssert(b.waitForExistence(timeout: 8))
        b.tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 10), "AI tool was refused with a video on screen")
    }

    func testAdjustOpensWithControls() {
        openDemo()
        openTool("Adjust")
        XCTAssert(app.buttons["Color"].firstMatch.waitForExistence(timeout: 8), "Adjust opened with nothing to adjust")
    }

    private func clip(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'starts at'", "\(name), V1")).firstMatch
    }

    func testSwipingTheTimelineScrollsInsteadOfMovingClips() {
        openDemo()
        Thread.sleep(forTimeInterval: 4)
        for _ in 0..<3 { tap("Zoom in") }
        Thread.sleep(forTimeInterval: 1)
        let dusk = clip("Dusk")
        XCTAssert(dusk.waitForExistence(timeout: 8))
        let label = dusk.label, x = dusk.frame.minX
        let w = app.windows.firstMatch.frame, y = dusk.frame.midY / w.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: y)), withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 2)
        shot("timeline-scrolled")
        XCTAssertFalse(app.buttons["Undo"].isEnabled, "the swipe edited the project")
        if dusk.exists {
            XCTAssertEqual(dusk.label, label, "the swipe moved the clip in time")
            XCTAssertLessThan(dusk.frame.minX, x - 60, "the timeline did not scroll")
        }
    }

    func testScrollBarAndFitReachTheEndOfTheVideo() {
        openDemo()
        Thread.sleep(forTimeInterval: 4)
        for _ in 0..<4 { tap("Zoom in") }
        let bar = app.descendants(matching: .any)["Timeline scroll bar"].firstMatch
        XCTAssert(bar.waitForExistence(timeout: 8), "no scrollbar")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)))
        Thread.sleep(forTimeInterval: 2)
        shot("timeline-scrollbar")
        let w = app.windows.firstMatch.frame, ember = clip("Ember")
        XCTAssert(ember.exists && ember.frame.maxX > 120 && ember.frame.maxX < w.maxX + 5, "scrollbar did not reach the end")
        tap("Show whole video")
        Thread.sleep(forTimeInterval: 2)
        let dusk = clip("Dusk")
        XCTAssert(dusk.exists && dusk.frame.minX > 100 && ember.exists && ember.frame.maxX < w.maxX, "Fit does not show the whole video")
    }

    func testTimelineFollowsThePlayheadToTheEnd() {
        openDemo()
        Thread.sleep(forTimeInterval: 4)
        for _ in 0..<4 { tap("Zoom in") }
        tap("Go to end")
        Thread.sleep(forTimeInterval: 2)
        shot("timeline-end")
        let ember = clip("Ember"), w = app.windows.firstMatch.frame
        XCTAssert(ember.exists && ember.frame.maxX > 120 && ember.frame.maxX < w.maxX + 5, "the end of the video is not on screen")
    }

    func testTransitionBetweenTwoFullLengthVideos() {
        openDemo()
        tap("Edit"); tap("Select all"); tap("Ripple delete"); tap("Done")
        tap("Media")
        tap("Add Dusk.mov to timeline"); tap("Add Tide.mov to timeline")
        tap("Done")
        XCTAssertFalse(app.buttons["Cross dissolve transition"].exists, "demo clips were not cleared")
        tap("Transitions"); tap("Wipe")
        Thread.sleep(forTimeInterval: 2)
        shot("after-transition-tap")
        print("ALERT_EXISTS", app.alerts.firstMatch.exists, app.alerts.firstMatch.exists ? app.alerts.firstMatch.debugDescription : "")
        if app.alerts.firstMatch.exists { return XCTFail("transition was refused with an alert") }
        if app.navigationBars["Transitions"].exists { tap("Done") }
        XCTAssert(app.buttons["Wipe transition"].waitForExistence(timeout: 8), "no transition between the two videos")
    }

    func testVideoClipsAreVisibleUnderThePreview() {
        openDemo()
        shot("timeline")
        let clip = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Dusk, V1'")).firstMatch
        XCTAssert(clip.waitForExistence(timeout: 8))
        let toolbar = app.buttons["Media"].firstMatch.frame
        XCTAssert(app.windows.firstMatch.frame.contains(clip.frame) && clip.frame.maxY < toolbar.minY, "the first video clip is not on screen: \(clip.frame)")
        XCTAssert(app.buttons["Add videos"].isHittable, "no way to add another video from the timeline")
    }

    func testTitleClipShowsTheVideoUnderIt() {
        openDemo()
        Thread.sleep(forTimeInterval: 3)
        shot("title-clip")
        let title = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS ', T1, starts at'")).firstMatch
        XCTAssert(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Over Dusk")
    }

    func testEditUndoAndPersistence() {
        openDemo()
        tap("Text")
        XCTAssert(app.navigationBars["Text"].waitForExistence(timeout: 5))
        shot("text-panel")
        tap("Done")
        tap("Add marker")
        XCTAssert(app.buttons["Undo"].isEnabled, "edit did not register")
        tap("Undo")
        XCTAssert(app.buttons["Redo"].isEnabled, "undo did not register")
        tap("Redo")
        tap("Back to projects")
        XCTAssert(app.staticTexts["VELORA Demo"].firstMatch.waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 4)
        shot("home-with-poster")
        app.terminate(); app.launch()
        XCTAssert(app.staticTexts["VELORA Demo"].firstMatch.waitForExistence(timeout: 15), "project did not survive a relaunch")
    }
}
