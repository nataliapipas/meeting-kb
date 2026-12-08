import Cocoa
import Carbon.HIToolbox
import CoreAudio
import AudioToolbox
import AVFoundation

// MARK: - Config
// Change with: defaults write io.github.nataliapipas.quickrec outputDir ~/some/folder
let OUTPUT_DIR   = ((UserDefaults.standard.string(forKey: "outputDir") ?? "~/Documents/QuickRec")
                    as NSString).expandingTildeInPath
let INPUT_DEVICE = "Aggregate Device"        // CoreAudio aggregate (mic + BlackHole)
let MULTI_OUTPUT = "Multi-Output Device"      // speakers + BlackHole, for system-audio capture
let SYSTEM_AUDIO_SUBDEVICE = "BlackHole"      // sub-device name prefix carrying system audio
let LOG_PATH     = ("~/Library/Logs/QuickRec.log" as NSString).expandingTildeInPath
// Knowledge base to offer /add-knowledge into after a save. build.sh points it at this repo;
// change with: defaults write io.github.nataliapipas.quickrec knowledgeDir ~/path/to/kb
// The offer is skipped when the folder has no transcribe.sh (i.e. it isn't a KB root).
let KNOWLEDGE_DIR = UserDefaults.standard.string(forKey: "knowledgeDir")
                     .map { ($0 as NSString).expandingTildeInPath }
let MIN_INGEST_SECONDS = 180.0   // add-knowledge skips anything shorter, so don't offer it

// Capture runs through a CoreAudio HAL IOProc on the aggregate device rather than
// shelling out to `ffmpeg -f avfoundation`. Measured: ffmpeg's avfoundation
// input silently DROPPED ~10% of every recording (a 61-min meeting held 54:41 of audio),
// spread as ~12ms gaps throughout. It is not a device or sample-rate problem — the bare
// built-in mic loses the same ~10%, and neither -drop_late_frames nor -thread_queue_size
// changes it. A HAL IOProc on the same device loses ~0.02%.
//
// Output is stereo: LEFT = microphone, RIGHT = system audio (other call participants).
// Keeping them separated is lossless and downmixes cleanly (`ffmpeg -ac 1` sums them);
// it also leaves the door open to crude speaker separation later.

// MARK: - Helpers
func fourCC(_ s: String) -> OSType {
    var r: OSType = 0
    for c in s.utf8 { r = (r << 8) + OSType(c) }
    return r
}

func timestamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: Date())
}

func logLine(_ s: String) {
    let line = "[\(timestamp())] \(s)\n"
    if !FileManager.default.fileExists(atPath: LOG_PATH) {
        FileManager.default.createFile(atPath: LOG_PATH, contents: nil)
    }
    if let h = FileHandle(forWritingAtPath: LOG_PATH) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    }
}

// MARK: - CoreAudio device switching
func allDeviceIDs() -> [AudioDeviceID] {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

func deviceName(_ id: AudioDeviceID) -> String? {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr,
          let cf = name?.takeRetainedValue() else { return nil }
    return cf as String
}

func findDevice(named name: String) -> AudioDeviceID? {
    for id in allDeviceIDs() where deviceName(id) == name { return id }
    return nil
}

func defaultOutputDevice() -> AudioDeviceID {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var dev = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
    return dev
}

@discardableResult
func setDefaultOutputDevice(_ id: AudioDeviceID) -> OSStatus {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var dev = id
    let size = UInt32(MemoryLayout<AudioDeviceID>.size)
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &dev)
}

/// The device macOS routes alerts and sound effects to. QuickRec never changes this
/// one, so it stays pointed at a real, volume-controllable device — which makes it a
/// safe fallback when the device we came from is gone.
func defaultSystemOutputDevice() -> AudioDeviceID {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var dev = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
    return dev
}

/// A device's persistent identifier. Unlike AudioDeviceID this survives devices
/// coming and going, so it is what we remember across a recording.
func deviceUID(_ id: AudioDeviceID) -> String? {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceUID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var uid: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &uid) == noErr,
          let cf = uid?.takeRetainedValue() else { return nil }
    return cf as String
}

func findDevice(uid: String) -> AudioDeviceID? {
    for id in allDeviceIDs() where deviceUID(id) == uid { return id }
    return nil
}

func nominalSampleRate(_ id: AudioDeviceID) -> Double {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var r: Double = 0
    var size = UInt32(MemoryLayout<Double>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &r) == noErr, r > 0 else { return 48000 }
    return r
}

/// Per-buffer channel counts the device presents for capture, in IOProc buffer order.
func inputBufferChannelCounts(_ id: AudioDeviceID) -> [Int] {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return [] }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.map { Int($0.mNumberChannels) }
}

/// Which IOProc buffer index carries system audio, resolved via the aggregate's
/// sub-device order rather than assuming a fixed position — the user can reorder
/// sub-devices in Audio MIDI Setup, and one buffer is contributed per sub-device.
func systemAudioBufferIndex(_ aggregate: AudioDeviceID) -> Int? {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyOwnedObjects,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(aggregate, &addr, 0, nil, &size) == noErr else { return nil }
    var subs = [AudioObjectID](repeating: 0, count: Int(size)/MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(aggregate, &addr, 0, nil, &size, &subs) == noErr else { return nil }

    // Keep only sub-devices that actually contribute capture buffers, in order.
    var bufferIndex = 0
    for s in subs {
        let counts = inputBufferChannelCounts(s)
        guard !counts.isEmpty else { continue }
        if (deviceName(s) ?? "").hasPrefix(SYSTEM_AUDIO_SUBDEVICE) { return bufferIndex }
        bufferIndex += counts.count
    }
    return nil
}

// MARK: - Default-output switching
//
// Recording system audio requires the default output to be the Multi-Output Device
// (speakers + BlackHole). That device has NO volume control, so while it is selected
// the keyboard volume keys silently do nothing — and nothing on screen points at
// QuickRec as the reason. Getting back out is therefore not best-effort: every path
// that switches away must be able to switch back.
enum OutputGuard {
    private static let key = "quickrec.savedOutputUID"

    /// Switch to the multi-output device, remembering where to return.
    static func engage() {
        let current = defaultOutputDevice()
        // Remember by UID, not AudioDeviceID: IDs get reassigned whenever devices come
        // and go (a wireless headset going to sleep mid-meeting is enough), and setting
        // a stale ID fails silently.
        //
        // Never remember the multi-output device itself. Doing so makes the switch
        // self-perpetuating: every later "restore" puts it right back, and the volume
        // keys never work again.
        if deviceName(current) != MULTI_OUTPUT, let uid = deviceUID(current) {
            UserDefaults.standard.set(uid, forKey: key)
        }
        guard let m = findDevice(named: MULTI_OUTPUT) else {
            logLine("\(MULTI_OUTPUT) not found; leaving output unchanged — system audio will be missing")
            return
        }
        let st = setDefaultOutputDevice(m)
        if st == noErr {
            logLine("output -> \(MULTI_OUTPUT)")
        } else {
            logLine("ERROR: could not switch output to \(MULTI_OUTPUT) (\(st))")
        }
    }

    /// Put the default output back. Safe to call at any time, including when nothing was
    /// switched — it runs on stop, on quit, and at launch, so a crash or force-quit that
    /// stranded the Mac on the multi-output device gets cleaned up on the next start.
    static func restore(reason: String) {
        guard deviceName(defaultOutputDevice()) == MULTI_OUTPUT else {
            // Either we never switched, or the user picked an output themselves during
            // the recording. Their choice wins; just drop the stale note.
            UserDefaults.standard.removeObject(forKey: key)
            return
        }

        var target = UserDefaults.standard.string(forKey: key).flatMap { findDevice(uid: $0) }
        if target == nil {
            // The device we came from is gone (headset disconnected, say). Fall back to
            // wherever alerts go, which is always a real device.
            let sys = defaultSystemOutputDevice()
            if deviceName(sys) != MULTI_OUTPUT { target = sys }
        }
        guard let dev = target, deviceName(dev) != MULTI_OUTPUT else {
            logLine("WARNING: could not restore output (\(reason)) — no usable device found; "
                  + "still on \(MULTI_OUTPUT), so the volume keys will not work")
            return
        }
        let st = setDefaultOutputDevice(dev)
        if st == noErr {
            UserDefaults.standard.removeObject(forKey: key)
            logLine("output -> \(deviceName(dev) ?? "?") (\(reason))")
        } else {
            logLine("ERROR: could not restore output to \(deviceName(dev) ?? "?") (\(st))")
        }
    }
}

// MARK: - Recorder
enum RecState { case idle, recording, paused }

final class Recorder {
    private(set) var state: RecState = .idle
    private var stamp = ""

    // capture state
    private var device: AudioDeviceID?
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private var outFormat: AVAudioFormat?
    private var tempPath = ""
    private var sysBufIndex: Int?
    private var sampleRate: Double = 48000
    private let writeQueue = DispatchQueue(label: "quickrec.write")
    private var framesWritten: Int64 = 0     // guarded by writeQueue
    private var recordedSeconds: Double = 0  // accumulated across pause/resume

    /// Called on the main thread with the saved path and its length in seconds. When nil
    /// (selftest), the file is just revealed in Finder.
    var onSaved: ((String, Double) -> Void)?

    func toggleRecordPause() {
        switch state {
        case .idle:      start()
        case .recording: pause()
        case .paused:    resume()
        }
    }

    func start(switchOutput: Bool = true) {
        guard state == .idle else { return }
        guard let dev = findDevice(named: INPUT_DEVICE) else {
            logLine("ERROR: input device '\(INPUT_DEVICE)' not found — not recording")
            return
        }
        stamp = timestamp()
        device = dev
        sampleRate = nominalSampleRate(dev)
        sysBufIndex = systemAudioBufferIndex(dev)
        let layout = inputBufferChannelCounts(dev)
        if sysBufIndex == nil {
            logLine("WARNING: no '\(SYSTEM_AUDIO_SUBDEVICE)' sub-device found in \(INPUT_DEVICE) "
                  + "(buffers: \(layout)) — recording MIC ONLY, other participants will be missing")
        }

        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            logLine("ERROR: could not build output format"); return
        }
        outFormat = fmt
        tempPath = "\(NSTemporaryDirectory())quickrec-\(stamp).m4a"
        try? FileManager.default.removeItem(atPath: tempPath)
        do {
            file = try AVAudioFile(forWriting: URL(fileURLWithPath: tempPath), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000,
            ])
        } catch {
            logLine("ERROR: could not open output file: \(error)"); return
        }

        framesWritten = 0
        recordedSeconds = 0
        // Switch the output only once capture is definitely going to start. Switching
        // first meant a failure here returned with state still .idle, and stopAndSave()
        // -- the only thing that switched back -- returns early when idle, stranding the
        // Mac on a device with no volume control.
        guard createProc(dev) else {
            file = nil
            outFormat = nil
            device = nil
            try? FileManager.default.removeItem(atPath: tempPath)
            return
        }
        if switchOutput { OutputGuard.engage() }
        AudioDeviceStart(dev, procID!)
        state = .recording
        logLine("start session \(stamp) — \(Int(sampleRate))Hz, buffers \(layout), "
              + "system-audio buffer index \(sysBufIndex.map(String.init) ?? "none")")
    }

    func pause() {
        guard state == .recording, let dev = device, let pid = procID else { return }
        AudioDeviceStop(dev, pid)
        state = .paused
        logLine("pause")
    }

    func resume() {
        guard state == .paused, let dev = device, let pid = procID else { return }
        AudioDeviceStart(dev, pid)
        state = .recording
        logLine("resume")
    }

    func stopAndSave() {
        guard state != .idle else { return }
        if let dev = device, let pid = procID {
            AudioDeviceStop(dev, pid)
            AudioDeviceDestroyIOProcID(dev, pid)
        }
        procID = nil
        OutputGuard.restore(reason: "stop")
        state = .idle
        finalize()
    }

    /// Copies each capture buffer into a stereo PCM buffer (L = mic, R = system audio)
    /// and hands the file write to a serial queue, keeping disk I/O off the audio thread.
    private func createProc(_ dev: AudioDeviceID) -> Bool {
        var pid: AudioDeviceIOProcID?
        let sysIdx = sysBufIndex
        let status = AudioDeviceCreateIOProcIDWithBlock(&pid, dev, nil) {
            [weak self] (_, inData, _, _, _) in
            guard let self = self, let fmt = self.outFormat else { return }
            let bufs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard bufs.count > 0 else { return }

            // Frame count from the first non-system buffer (the mic side).
            let micIdx = (0..<bufs.count).first { $0 != sysIdx } ?? 0
            let micBuf = bufs[micIdx]
            let micCh = max(Int(micBuf.mNumberChannels), 1)
            let frames = Int(micBuf.mDataByteSize) / 4 / micCh
            guard frames > 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))
            else { return }
            pcm.frameLength = AVAudioFrameCount(frames)
            guard let out = pcm.floatChannelData else { return }
            let outL = out[0], outR = out[1]

            if let mic = micBuf.mData?.assumingMemoryBound(to: Float.self) {
                for i in 0..<frames {
                    var s: Float = 0
                    for c in 0..<micCh { s += mic[i * micCh + c] }
                    outL[i] = s / Float(micCh)
                }
            } else {
                for i in 0..<frames { outL[i] = 0 }
            }

            if let sysIdx = sysIdx, sysIdx < bufs.count,
               let sys = bufs[sysIdx].mData?.assumingMemoryBound(to: Float.self) {
                let ch = max(Int(bufs[sysIdx].mNumberChannels), 1)
                let avail = Int(bufs[sysIdx].mDataByteSize) / 4 / ch
                let n = min(frames, avail)
                for i in 0..<n {
                    var s: Float = 0
                    for c in 0..<ch { s += sys[i * ch + c] }
                    outR[i] = s / Float(ch)
                }
                if n < frames { for i in n..<frames { outR[i] = 0 } }
            } else {
                for i in 0..<frames { outR[i] = 0 }
            }

            self.writeQueue.async {
                try? self.file?.write(from: pcm)
                self.framesWritten += Int64(frames)
            }
        }
        guard status == noErr, pid != nil else {
            logLine("ERROR: AudioDeviceCreateIOProcID failed (\(status))")
            return false
        }
        procID = pid
        return true
    }

    private func finalize() {
        // Drain queued writes, then release the file so the MPEG-4 moov atom is written.
        writeQueue.sync {}
        let frames = writeQueue.sync { framesWritten }
        file = nil
        outFormat = nil
        device = nil

        guard frames > 0, FileManager.default.fileExists(atPath: tempPath),
              fileSize(tempPath) > 1024 else {
            logLine("no audio captured — nothing saved")
            try? FileManager.default.removeItem(atPath: tempPath)
            return
        }

        let final = "\(OUTPUT_DIR)/rec-\(stamp).m4a"
        try? FileManager.default.createDirectory(atPath: OUTPUT_DIR, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: final)
        do {
            try FileManager.default.moveItem(atPath: tempPath, toPath: final)
        } catch {
            logLine("ERROR: could not move recording into place: \(error)")
            return
        }
        let secs = Double(frames) / sampleRate
        logLine(String(format: "saved %@ (%.1f min, %lld frames)", final, secs / 60, frames))
        if let onSaved = onSaved {
            onSaved(final, secs)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: final)])
        }
    }

    private func fileSize(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0
    }

}

// MARK: - Global hotkey handler (C callback, no captures)
private func hotKeyHandler(_ callRef: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var hkID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &hkID)
    if status == noErr {
        DispatchQueue.main.async {
            switch hkID.id {
            case 1: AppController.shared.toggle()
            case 2: AppController.shared.stopSave()
            default: break
            }
        }
    }
    return noErr
}

// MARK: - App controller (status bar + menu + hotkeys)
final class AppController: NSObject {
    static let shared = AppController()
    let recorder = Recorder()
    private var statusItem: NSStatusItem!
    private var hotKeyRefs: [EventHotKeyRef?] = []

    var quitting = false

    func setup() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        registerHotkeys()
        recorder.onSaved = { [weak self] path, secs in self?.recordingSaved(path, secs) }
        updateUI()
    }

    @objc func toggle()   { recorder.toggleRecordPause(); updateUI() }
    @objc func stopSave() { recorder.stopAndSave(); updateUI() }
    @objc func openFolder() {
        try? FileManager.default.createDirectory(atPath: OUTPUT_DIR, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: OUTPUT_DIR))
    }
    @objc func quitApp()  { quitting = true; recorder.stopAndSave(); NSApp.terminate(nil) }

    // MARK: Knowledge-base hand-off

    private func knowledgeRoot() -> String? {
        guard let dir = KNOWLEDGE_DIR,
              FileManager.default.fileExists(atPath: "\(dir)/transcribe.sh") else { return nil }
        return dir
    }

    /// After a save, offer to ingest it with /add-knowledge. Skipped for short clips (the
    /// skill ignores them anyway), on quit (a modal would hold up termination), and when no
    /// knowledge base is configured — those just get the Finder reveal.
    private func recordingSaved(_ path: String, _ secs: Double) {
        guard !quitting, secs >= MIN_INGEST_SECONDS, let kb = knowledgeRoot() else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return
        }
        // Defer past the stop handler so the menu-bar icon flips back to idle first.
        DispatchQueue.main.async { self.askToIngest(path, secs, kb) }
    }

    private func askToIngest(_ path: String, _ secs: Double, _ kb: String) {
        // The modal loop still drains the main queue, so the hotkeys keep working (a new
        // recording can start) while this is open.
        let alert = NSAlert()
        alert.messageText = "Add this recording to the knowledge base?"
        alert.informativeText = String(format: "%@ (%.0f min)\n\nOpens Terminal and runs /add-knowledge. "
            + "By default the audio is deleted once it's transcribed.",
            (path as NSString).lastPathComponent, secs / 60)
        alert.addButton(withTitle: "Add to KB")
        alert.addButton(withTitle: "Add, keep audio")
        alert.addButton(withTitle: "Not now")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:  launchAddKnowledge(path, keep: false, kb: kb)
        case .alertSecondButtonReturn: launchAddKnowledge(path, keep: true, kb: kb)
        default:
            logLine("add-knowledge declined for \(path)")
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    /// Runs `claude "/add-knowledge <path>"` in a new Terminal window, from the KB root.
    /// Terminal rather than a headless `claude -p`: a menu-bar app doesn't get the login
    /// shell's PATH (claude, ffmpeg, whisper-cli), a headless run would need its tool
    /// permissions pre-granted — including deleting the source — and any failure would be
    /// invisible. In Terminal it's an ordinary interactive session.
    private func launchAddKnowledge(_ path: String, keep: Bool, kb: String) {
        func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        func asq(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let arg = "/add-knowledge \"\(path)\"" + (keep ? " keep" : "")
        let cmd = "cd \(shq(kb)) && claude \(shq(arg))"
        let script = "tell application \"Terminal\"\n  activate\n  do script \(asq(cmd))\nend tell"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let err = Pipe()
        p.standardError = err
        p.terminationHandler = { proc in
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if proc.terminationStatus == 0 {
                logLine("add-knowledge started in Terminal for \(path)\(keep ? " (keep)" : "")")
            } else {
                // Usually the Automation permission (System Settings → Privacy & Security →
                // Automation → QuickRec → Terminal) was denied.
                logLine("ERROR: could not start add-knowledge in Terminal (\(proc.terminationStatus)): "
                      + msg.trimmingCharacters(in: .whitespacesAndNewlines))
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
        }
        do { try p.run() } catch { logLine("ERROR: could not run osascript: \(error)") }
    }

    private func statusImage(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "QuickRec")
        img?.isTemplate = true
        return img
    }

    func updateUI() {
        if let b = statusItem.button {
            switch recorder.state {
            case .idle:
                b.image = statusImage("mic"); b.contentTintColor = nil
            case .recording:
                b.image = statusImage("record.circle.fill"); b.contentTintColor = .systemRed
            case .paused:
                b.image = statusImage("pause.circle.fill"); b.contentTintColor = .systemOrange
            }
        }
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let stateTitle: String
        switch recorder.state {
        case .idle:      stateTitle = "Idle"
        case .recording: stateTitle = "\u{25CF} Recording"
        case .paused:    stateTitle = "\u{275A}\u{275A} Paused"
        }
        let st = NSMenuItem(title: stateTitle, action: nil, keyEquivalent: "")
        st.isEnabled = false
        menu.addItem(st)
        menu.addItem(.separator())

        let toggleTitle: String
        switch recorder.state {
        case .idle:      toggleTitle = "Start Recording"
        case .recording: toggleTitle = "Pause"
        case .paused:    toggleTitle = "Resume"
        }
        let t = NSMenuItem(title: "\(toggleTitle)  (\u{2318}\u{21E7}6)", action: #selector(toggle), keyEquivalent: "")
        t.target = self; t.isEnabled = true
        menu.addItem(t)

        let stop = NSMenuItem(title: "Stop & Save  (\u{2318}\u{21E7}7)", action: #selector(stopSave), keyEquivalent: "")
        stop.target = self; stop.isEnabled = (recorder.state != .idle)
        menu.addItem(stop)

        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Recordings Folder", action: #selector(openFolder), keyEquivalent: "")
        open.target = self; open.isEnabled = true
        menu.addItem(open)

        let quit = NSMenuItem(title: "Quit QuickRec", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self; quit.isEnabled = true
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func registerHotkeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), hotKeyHandler, 1, &spec, nil, nil)
        registerOne(id: 1, key: UInt32(kVK_ANSI_6))
        registerOne(id: 2, key: UInt32(kVK_ANSI_7))
    }

    private func registerOne(id: UInt32, key: UInt32) {
        var ref: EventHotKeyRef?
        let hid = EventHotKeyID(signature: fourCC("QREC"), id: id)
        let mods = UInt32(cmdKey | shiftKey)
        let status = RegisterEventHotKey(key, mods, hid, GetEventDispatcherTarget(), 0, &ref)
        if status != noErr { logLine("hotkey \(id) register failed: \(status)") }
        hotKeyRefs.append(ref)
    }
}

// MARK: - App delegate
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppController.shared.setup()
        logLine("launched")
        // A previous run that crashed or was force-quit never got to switch the output
        // back, and the symptom (dead volume keys) gives no hint where it came from.
        OutputGuard.restore(reason: "launch cleanup")
    }
    func applicationWillTerminate(_ notification: Notification) {
        AppController.shared.quitting = true   // logout/shutdown: no modal prompt
        AppController.shared.recorder.stopAndSave()
        OutputGuard.restore(reason: "quit")
    }
}

// MARK: - Entry point
if CommandLine.arguments.contains("selftest") {
    // Headless exercise of the full pipeline: start -> pause -> resume -> stop.
    // Optional total record duration in seconds: `QuickRec selftest 180`
    // (split either side of the pause). Useful for measuring capture loss over a
    // realistic length — short clips are dominated by fixed start/stop overhead.
    //
    // Leaves the system output alone unless asked with `selftest output`. That path is
    // worth exercising deliberately: when it failed to switch back it left the Mac on a
    // device with no volume control, which reads as "the volume keys are broken" rather
    // than as anything to do with QuickRec.
    let total = CommandLine.arguments.compactMap(Double.init).first ?? 4.5
    let half = total / 2
    let testOutput = CommandLine.arguments.contains("output")
    let before = deviceName(defaultOutputDevice()) ?? "?"
    let r = Recorder()
    r.start(switchOutput: testOutput)
    Thread.sleep(forTimeInterval: half)
    r.pause()
    Thread.sleep(forTimeInterval: 0.8)
    r.resume()
    Thread.sleep(forTimeInterval: half)
    r.stopAndSave()
    print(String(format: "selftest complete (%.1fs recorded) — see %@ and %@", total, OUTPUT_DIR, LOG_PATH))
    if testOutput {
        let after = deviceName(defaultOutputDevice()) ?? "?"
        print("output before=\(before) after=\(after) — \(after == before ? "RESTORED" : "LEAKED")")
        exit(after == before ? 0 : 1)
    }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
