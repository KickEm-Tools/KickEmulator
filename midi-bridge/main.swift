import Foundation
import CoreMIDI

struct Mapping: Decodable {
    var channel = 1
    var noteBase = 36
    var padNames: [String] = (1...16).map { "Pad \($0)" }
    var buttonNotes: [String: Int] = [:]
    var buttonCC: [String: Int] = [:]
    var buttonModes: [String: String] = [:]
    var buttonPressValues: [String: Int] = [:]
    var alternatingButtons: [String: [String]] = [:]
    var alternateIndex: [Int: Int] = [:]
    var modifierCC: Int?
    var modifierButtonCC: Int?
    var modifierButtons: [String] = []
    var modifierButtonTriggerValue = 127
    var modifierMappings: [String: [String]] = [:]
    var modifierHoldButtons: [String] = []
    var modifierToggleCCs: [Int] = []
    var jogCC: [String: Int] = [:]
    var modifierActive = false
    var pendingModifierButton: String?
    var encoders: [String: Int] = ["P1": 1, "P2": 2, "P3": 3, "P4": 4]
    var sliderCC: Int?
    var relativeCC: [Int] = []
    var device: String?
    var outputDevice: String?
    var ledFeedback: [String: Int] = [:]
    var screenFeedbackCCs: [String: Int] = [:]
    enum CodingKeys: String, CodingKey { case channel, noteBase, padNames, buttonNotes, buttonCC, buttonModes, buttonPressValues, alternatingButtons, modifierCC, modifierButtonCC, modifierButtons, modifierButtonTriggerValue, modifierMappings, modifierHoldButtons, modifierToggleCCs, jogCC, encoders, sliderCC, relativeCC, device, outputDevice, ledFeedback, screenFeedbackCCs }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channel = try c.decodeIfPresent(Int.self, forKey: .channel) ?? 1
        noteBase = try c.decodeIfPresent(Int.self, forKey: .noteBase) ?? 36
        padNames = try c.decodeIfPresent([String].self, forKey: .padNames) ?? (1...16).map { "Pad \($0)" }
        buttonNotes = try c.decodeIfPresent([String: Int].self, forKey: .buttonNotes) ?? [:]
        buttonCC = try c.decodeIfPresent([String: Int].self, forKey: .buttonCC) ?? [:]
        buttonModes = try c.decodeIfPresent([String: String].self, forKey: .buttonModes) ?? [:]
        buttonPressValues = try c.decodeIfPresent([String: Int].self, forKey: .buttonPressValues) ?? [:]
        alternatingButtons = try c.decodeIfPresent([String: [String]].self, forKey: .alternatingButtons) ?? [:]
        modifierCC = try c.decodeIfPresent(Int.self, forKey: .modifierCC)
        modifierButtonCC = try c.decodeIfPresent(Int.self, forKey: .modifierButtonCC)
        modifierButtons = try c.decodeIfPresent([String].self, forKey: .modifierButtons) ?? []
        modifierButtonTriggerValue = try c.decodeIfPresent(Int.self, forKey: .modifierButtonTriggerValue) ?? 127
        modifierMappings = try c.decodeIfPresent([String: [String]].self, forKey: .modifierMappings) ?? [:]
        modifierHoldButtons = try c.decodeIfPresent([String].self, forKey: .modifierHoldButtons) ?? []
        modifierToggleCCs = try c.decodeIfPresent([Int].self, forKey: .modifierToggleCCs) ?? []
        jogCC = try c.decodeIfPresent([String: Int].self, forKey: .jogCC) ?? [:]
        encoders = try c.decodeIfPresent([String: Int].self, forKey: .encoders) ?? ["P1": 1, "P2": 2, "P3": 3, "P4": 4]
        sliderCC = try c.decodeIfPresent(Int.self, forKey: .sliderCC)
        relativeCC = try c.decodeIfPresent([Int].self, forKey: .relativeCC) ?? []
        device = try c.decodeIfPresent(String.self, forKey: .device)
        outputDevice = try c.decodeIfPresent(String.self, forKey: .outputDevice)
        ledFeedback = try c.decodeIfPresent([String: Int].self, forKey: .ledFeedback) ?? [:]
        screenFeedbackCCs = try c.decodeIfPresent([String: Int].self, forKey: .screenFeedbackCCs) ?? [:]
    }
}

final class Bridge {
    var mapping: Mapping
    let mappingURL: URL
    var mappingStamp = ""
    let mappingLock = NSRecursiveLock()
    var outputPort = MIDIPortRef()
    var outputDestination = MIDIEndpointRef()
    let lock = NSLock()
    var writes: [String] = []
    var lastCC: [Int: Int] = [:]
    var buttonDown: Set<Int> = []
    var panelLogPath: String?
    var panelLogOffset: UInt64 = 0
    var ledStates: [Int: Int] = [:]
    var ledIDStates: [Int: Int] = [:]
    var screenFeedbackStates: [Int: Int] = [:]
    var latchActive = false
    var latchedPads: Set<String> = []
    var tcDialogOpen = false
    var kickLogPath: String?
    var kickLogOffset: UInt64 = 0
    var tcCancelPending = false
    var deferredPanelPresses: [String] = []
    var menuScreenTapPending = false
    // Remember targets only for modifier buttons configured as held controls.
    // Toggle-style CC buttons can emit the same nonzero value on every click.
    var activeModifierTargets: [Int: String] = [:]
    var sequence = 0
    var timer: DispatchSourceTimer?
    init(_ mapping: Mapping, mappingURL: URL) {
        self.mapping = mapping
        self.mappingURL = mappingURL
        self.mappingStamp = currentMappingStamp() ?? ""
    }
    func currentMappingStamp() -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: mappingURL.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(size):\(modified.timeIntervalSince1970)"
    }
    func reloadMappingIfChanged() {
        guard let stamp = currentMappingStamp(), stamp != mappingStamp else { return }
        mappingStamp = stamp
        do {
            let updated = try JSONDecoder().decode(Mapping.self, from: Data(contentsOf: mappingURL))
            mappingLock.lock(); defer { mappingLock.unlock() }
            var replacement = updated
            replacement.modifierActive = mapping.modifierActive
            mapping = replacement
            lastCC.removeAll(keepingCapacity: true)
            buttonDown.removeAll(keepingCapacity: true)
            fputs("bridge: reloaded mapping \(mappingURL.path)\n", stderr)
        } catch {
            fputs("bridge: mapping reload failed; keeping current mapping: \(error)\n", stderr)
        }
    }
    func sendCC(_ cc: Int, _ value: Int) {
        mappingLock.lock(); defer { mappingLock.unlock() }
        guard outputPort != 0, outputDestination != 0 else { return }
        var list = MIDIPacketList()
        let packet = MIDIPacketListInit(&list)
        let bytes: [UInt8] = [UInt8(0xB0 | (mapping.channel - 1)), UInt8(cc & 0x7f), UInt8(value & 0x7f)]
        bytes.withUnsafeBufferPointer { b in
            if let first = b.baseAddress { _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, packet, 0, b.count, first) }
        }
        let status = MIDISend(outputPort, outputDestination, &list)
        if status != noErr { fputs("bridge: LED CC \(cc)=\(value) send failed (\(status))\n", stderr) }
    }
    func consumeLEDLines(_ contents: String) {
        mappingLock.lock(); defer { mappingLock.unlock() }
        let exclusiveModeIDs: Set<Int> = [8, 9, 10, 12, 13, 14, 15, 16, 17, 32, 36, 40]
        for line in contents.split(separator: "\n") where line.contains("SimSerial: rx LED cmd=0 data=") {
            guard let marker = line.range(of: "SimSerial: rx LED cmd=0 data=") else { continue }
            let fields = line[marker.upperBound...].split(separator: "|", maxSplits: 1)[0].split(separator: ",")
            guard fields.count >= 2, let id = Int(fields[0].trimmingCharacters(in: .whitespaces)), let state = Int(fields[1].trimmingCharacters(in: .whitespaces)), let cc = mapping.ledFeedback[String(id)] else { continue }
            let value = state == 0 ? 0 : 127
            fputs("bridge: Kick mode LED id=\(id) state=\(value) -> Maschine CC \(cc)=\(value)\n", stderr)
            if value > 0 && exclusiveModeIDs.contains(id) {
                for (otherID, otherCC) in mapping.ledFeedback where otherCC != cc && Int(otherID).map(exclusiveModeIDs.contains) == true {
                    // Always send the clear, including during startup sync when
                    // the hardware may already have latched an LED on.
                    ledStates[otherCC] = 0
                    ledIDStates[Int(otherID) ?? -1] = 0
                    sendCC(otherCC, 0)
                }
            }
            ledIDStates[id] = value
            if id == 25 { setLatchActive(value > 0) }
            if let tcCC = mapping.buttonCC["TC"], cc == tcCC { setTCDialogOpen(value > 0) }
            let combinedValue = mapping.ledFeedback.contains { key, mappedCC in
                mappedCC == cc && (ledIDStates[Int(key) ?? -1] ?? 0) > 0
            } ? 127 : 0
            if ledStates[cc] != combinedValue { ledStates[cc] = combinedValue; sendCC(cc, combinedValue) }
        }
    }
    func syncLEDs(_ logPath: String) {
        mappingLock.lock(); defer { mappingLock.unlock() }
        panelLogPath = logPath
        // A panel log is append-only and can contain hours of old screen
        // transitions. Replaying those transitions as MIDI can briefly latch
        // many controller LEDs on. Seed from the last state for each LED.
        var finalStates: [Int: Int] = [:]
        if let contents = try? String(contentsOfFile: logPath, encoding: .utf8) {
            for line in contents.split(separator: "\n") where line.contains("SimSerial: rx LED cmd=0 data=") {
                guard let marker = line.range(of: "SimSerial: rx LED cmd=0 data=") else { continue }
                let fields = line[marker.upperBound...].split(separator: "|", maxSplits: 1)[0].split(separator: ",")
                guard fields.count >= 2, let id = Int(fields[0].trimmingCharacters(in: .whitespaces)), let state = Int(fields[1].trimmingCharacters(in: .whitespaces)) else { continue }
                finalStates[id] = state == 0 ? 0 : 127
            }
        }
        for id in mapping.ledFeedback.keys { ledIDStates[Int(id) ?? -1] = finalStates[Int(id) ?? -1] ?? 0 }
        latchActive = (ledIDStates[25] ?? 0) > 0
        for cc in Set(mapping.ledFeedback.values) { ledStates[cc] = 0; sendCC(cc, 0) }
        for cc in Set(mapping.ledFeedback.values) {
            let active = mapping.ledFeedback.contains { key, mappedCC in
                mappedCC == cc && (ledIDStates[Int(key) ?? -1] ?? 0) > 0
            }
            let value = active ? 127 : 0
            ledStates[cc] = value
            if value != 0 { sendCC(cc, value) }
        }
        fputs("bridge: synced \(mapping.ledFeedback.count) mode LEDs from Kick panel state\n", stderr)
        panelLogOffset = ((try? FileManager.default.attributesOfItem(atPath: logPath)[.size] as? NSNumber)?.uint64Value) ?? 0
    }
    func updateTCDialogState(_ contents: String, sendFeedback: Bool = true) {
        var isOpen = tcDialogOpen
        for line in contents.split(separator: "\n") {
            if line.contains("TimingCorrect: window shown") {
                isOpen = true
            } else if line.contains("on Cancel") || line.contains("on Apply") || line.contains("TestControl: click Cancel") || line.contains("TestControl: click Apply") || line.contains("TimingCorrect: Timing Correct ON") || line.contains("TimingCorrect: Timing Correct OFF") {
                isOpen = false
            }
        }
        setTCDialogOpen(isOpen, sendFeedback: sendFeedback)
    }
    func syncKickLog(_ logPath: String) {
        kickLogPath = logPath
        if let contents = try? String(contentsOfFile: logPath, encoding: .utf8) {
            tcDialogOpen = false
            updateTCDialogState(contents, sendFeedback: false)
            if tcDialogOpen, let cc = mapping.buttonCC["TC"] { sendCC(cc, 127) }
        }
        kickLogOffset = ((try? FileManager.default.attributesOfItem(atPath: logPath)[.size] as? NSNumber)?.uint64Value) ?? 0
    }
    func pollKickLog() {
        guard let kickLogPath, let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: kickLogPath)) else { return }
        defer { try? handle.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: kickLogPath)[.size] as? NSNumber)?.uint64Value ?? kickLogOffset
        if size < kickLogOffset { kickLogOffset = 0 }
        handle.seek(toFileOffset: kickLogOffset)
        let data = handle.readDataToEndOfFile(); kickLogOffset = size
        if let contents = String(data: data, encoding: .utf8) { updateTCDialogState(contents) }
    }
    func pollLEDs() {
        guard let panelLogPath, let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: panelLogPath)) else { return }
        defer { try? handle.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: panelLogPath)[.size] as? NSNumber)?.uint64Value ?? panelLogOffset
        if size < panelLogOffset { panelLogOffset = 0 }
        handle.seek(toFileOffset: panelLogOffset)
        let data = handle.readDataToEndOfFile(); panelLogOffset = size
        if let contents = String(data: data, encoding: .utf8) { consumeLEDLines(contents) }
    }
    func setLatchActive(_ active: Bool) {
        let wasActive = latchActive
        latchActive = active
        if wasActive && !active {
            for pad in latchedPads.sorted() { enqueue("up \"\(pad)\"") }
            latchedPads.removeAll()
        }
    }
    func setTCDialogOpen(_ open: Bool, sendFeedback: Bool = true) {
        mappingLock.lock(); defer { mappingLock.unlock() }
        let changed = tcDialogOpen != open
        tcDialogOpen = open
        guard let cc = mapping.buttonCC["TC"] else { return }
        let value = open ? 127 : 0
        ledStates[cc] = value
        if changed && sendFeedback { sendCC(cc, value) }
    }
    func setScreenFeedback(activeScreen: String?, inputValue: Int = 127) {
        for (screen, cc) in mapping.screenFeedbackCCs {
            let value = screen == activeScreen && inputValue > 0 ? 127 : 0
            if screenFeedbackStates[cc] != value {
                screenFeedbackStates[cc] = value
                sendCC(cc, value)
            }
        }
    }
    func dispatchModifierTarget(_ target: String, inputValue: Int = 127) {
        if target.hasPrefix("screen:") {
            let screen = String(target.dropFirst(7))
            setScreenFeedback(activeScreen: screen, inputValue: inputValue)
            enqueue("screen-click \"\(screen)\"")
        } else if target.hasPrefix("menu-screen-tap:") {
            setScreenFeedback(activeScreen: nil)
            let coordinates = target.dropFirst("menu-screen-tap:".count).split(separator: ":")
            if coordinates.count == 2, let x = Int(coordinates[0]), let y = Int(coordinates[1]) {
                guard !menuScreenTapPending else { return }
                menuScreenTapPending = true
                // Menu's Kick LED (ID 22) tells us whether opening it is needed.
                if (ledIDStates[22] ?? 0) == 0 { enqueueMenuButton("MENU") }
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(350)) {
                    self.mappingLock.lock(); defer { self.mappingLock.unlock() }
                    self.enqueue("screen-tap \(x) \(y)")
                    self.menuScreenTapPending = false
                }
            } else {
                fputs("bridge: invalid menu-screen-tap target \(target)\n", stderr)
            }
        } else if target.hasPrefix("screen-tap:") {
            setScreenFeedback(activeScreen: nil)
            let coordinates = target.dropFirst("screen-tap:".count).split(separator: ":")
            if coordinates.count == 2, let x = Int(coordinates[0]), let y = Int(coordinates[1]) {
                enqueue("screen-tap \(x) \(y)")
            } else {
                fputs("bridge: invalid screen-tap target \(target)\n", stderr)
            }
        } else if target.hasPrefix("shifted:") {
            setScreenFeedback(activeScreen: nil)
            let button = String(target.dropFirst("shifted:".count))
            enqueue("press \"SHIFT\"")
            enqueue("press \"\(button)\"")
            enqueue("press \"SHIFT\"")
        } else if target == "LATCH" {
            setScreenFeedback(activeScreen: nil)
            enqueue("press \"LATCH\"")
            setLatchActive(!latchActive)
        } else if !target.isEmpty {
            setScreenFeedback(activeScreen: nil)
            enqueue("press \"\(target)\"")
        }
    }
    func enqueueMenuButton(_ button: String) {
        setScreenFeedback(activeScreen: nil)
        let line = "press \"\(button)\""
        let cc = mapping.buttonCC[button] ?? -1
        let isMenuButton = (22...29).contains(cc) && button != "TC"
        if tcCancelPending {
            deferredPanelPresses.append(line)
        } else if button == "TC" {
            setTCDialogOpen(true)
            enqueue(line)
        } else if tcDialogOpen && isMenuButton {
            fputs("bridge: TC dialog open; cancelling before \(button)\n", stderr)
            setTCDialogOpen(false)
            tcCancelPending = true
            deferredPanelPresses.append(line)
            enqueue("screen-click \"Cancel\"")
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(250)) {
                self.mappingLock.lock(); defer { self.mappingLock.unlock() }
                let pending = self.deferredPanelPresses
                self.deferredPanelPresses.removeAll(keepingCapacity: true)
                self.tcCancelPending = false
                for command in pending { self.enqueue(command) }
            }
        } else {
            enqueue(line)
        }
    }
    func enqueue(_ line: String) { lock.lock(); writes.append(line); lock.unlock() }
    func flush() {
        lock.lock(); let batch = writes; writes.removeAll(keepingCapacity: true); lock.unlock()
        guard !batch.isEmpty else { return }
        var compact: [String] = []
        for line in batch {
            let parts = line.split(separator: " ")
            if parts.count == 3, parts[0] == "turn", let delta = Int(parts[2]), let last = compact.last {
                let prior = last.split(separator: " ")
                if prior.count == 3, prior[0] == "turn", prior[1] == parts[1], let old = Int(prior[2]) {
                    compact[compact.count - 1] = "turn \(parts[1]) \(old + delta)"
                    continue
                }
            }
            compact.append(line)
        }
        let env = ProcessInfo.processInfo.environment
        let base = env["KICKEM_CACHE"] ?? env["XDG_CACHE_HOME"] ?? NSHomeDirectory() + "/.cache"
        let path = env["KICKEM_RUN_DIR"] ?? base + "/kickem/run"
        let stateURL = URL(fileURLWithPath: path).appendingPathComponent("state.json")
        guard let data = try? Data(contentsOf: stateURL), let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let panelCtl = state["panel_control"] as? String else { fputs("bridge: no running emulator state at \(stateURL.path)\n", stderr); return }
        do {
            let isScreenCommand: (String) -> Bool = { $0.hasPrefix("screen-click ") || $0.hasPrefix("screen-tap ") }
            let panelLines = compact.filter { !isScreenCommand($0) }
            let screenLines = compact.filter { isScreenCommand($0) }
            for (ctl, lines, isScreen) in [(panelCtl, panelLines, false), (state["test_control"] as? String ?? "", screenLines, true)] where !lines.isEmpty && !ctl.isEmpty {
                let seqfile = ctl + ".seq"
                var next = (try? String(contentsOfFile: seqfile, encoding: .utf8)).flatMap(Int.init) ?? 0
                fputs("bridge: writing \(lines.count) command(s) to \(ctl)\n", stderr)
                let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: ctl)); defer { try? handle.close() }
                for command in lines {
                    next += 1
                    let line = isScreen ? String(command.dropFirst("screen-".count)) : command
                    handle.seekToEndOfFile(); handle.write(Data("\(next) \(line)\n".utf8))
                    fputs("bridge: sent \(next) \(line)\n", stderr)
                }
                try "\(next)\n".write(toFile: seqfile, atomically: true, encoding: .utf8)
            }
        } catch { fputs("bridge: control write failed: \(error)\n", stderr) }
    }
    func receive(_ packet: UnsafePointer<MIDIPacket>) {
        mappingLock.lock(); defer { mappingLock.unlock() }
        let p = packet.pointee, bytes = withUnsafeBytes(of: p.data) { Array($0.prefix(Int(p.length))) }
        var i = 0
        while i + 2 < bytes.count {
            let s = bytes[i], d1 = Int(bytes[i+1]), d2 = Int(bytes[i+2]), ch = Int(s & 0x0f) + 1, kind = s & 0xf0
            let isButtonCC = kind == 0xb0 && mapping.buttonCC.values.contains(d1)
            if !(isButtonCC && d2 == 0) {
                fputs(String(format: "MIDI status=%02X data=%d,%d channel=%d\n", s, d1, d2, ch), stdout)
                fflush(stdout)
            }
            if ch == mapping.channel && (kind == 0x90 || kind == 0x80) {
                let down = kind == 0x90 && d2 > 0
                if let button = mapping.buttonNotes.first(where: { $0.value == d1 })?.key {
                    enqueue(down ? "down \"\(button)\"" : "up \"\(button)\"")
                } else {
                    let pad = d1 - mapping.noteBase
                    if (0..<16).contains(pad) {
                        let name = mapping.padNames[pad]
                        if down {
                            if !latchActive || latchedPads.insert(name).inserted {
                                enqueue("down \"\(name)\" \(d2)")
                            }
                        } else if !latchedPads.contains(name) {
                            enqueue("up \"\(name)\"")
                        }
                    }
                }
            } else if kind == 0xb0, mapping.modifierCC == d1 {
                mapping.modifierActive = d2 > 0
            } else if kind == 0xb0, let direction = mapping.jogCC[String(d1)], d2 > 0 {
                enqueue("turn JOG \(direction)")
            } else if kind == 0xb0, let targets = mapping.modifierMappings[String(d1)], targets.count == 2 {
                let target = targets[mapping.modifierActive ? 1 : 0]
                if mapping.modifierToggleCCs.contains(d1), !mapping.modifierHoldButtons.contains(target) {
                    // These controller buttons send a click event for each press;
                    // they do not necessarily send a separate release value.
                    dispatchModifierTarget(target, inputValue: d2)
                } else if d2 == 0 {
                    if let activeTarget = activeModifierTargets.removeValue(forKey: d1), mapping.modifierHoldButtons.contains(activeTarget) {
                        enqueue("up \"\(activeTarget)\"")
                    }
                } else if activeModifierTargets[d1] == nil {
                    activeModifierTargets[d1] = target
                    if mapping.modifierHoldButtons.contains(target) {
                        enqueue("down \"\(target)\"")
                    } else { dispatchModifierTarget(target, inputValue: d2) }
                }
            } else if kind == 0xb0, mapping.modifierButtonCC == d1, mapping.modifierButtons.count == 2, d2 == mapping.modifierButtonTriggerValue {
                let target = mapping.modifierButtons[mapping.modifierActive ? 1 : 0]
                if target.hasPrefix("screen:") { enqueue("screen-click \"\(target.dropFirst(7))\"") }
                else { enqueue("press \"\(target)\"") }
            } else if kind == 0xb0, mapping.sliderCC == d1 {
                let value = Int((Double(d2) * 100.0 / 127.0).rounded())
                enqueue("slider \(value)")
                fputs("bridge: CC \(d1) slider \(d2)->\(value)\n", stderr)
            } else if kind == 0xb0, let sequence = mapping.alternatingButtons[String(d1)], sequence.count >= 2 {
                let index = mapping.alternateIndex[d1, default: 0] % sequence.count
                if !sequence[index].isEmpty { enqueue("press \"\(sequence[index])\"") }
                mapping.alternateIndex[d1] = index + 1
            } else if kind == 0xb0, let button = mapping.buttonCC.first(where: { $0.value == d1 })?.key {
                if let trigger = mapping.buttonPressValues[button] {
                    if d2 == trigger { enqueue("press \"\(button)\"") }
                } else if mapping.buttonModes[button] == "toggle" {
                    enqueueMenuButton(button)
                } else if d2 > 0 {
                    if buttonDown.insert(d1).inserted {
                        if mapping.buttonModes[button] == "hold" { enqueue("down \"\(button)\"") }
                        else { enqueueMenuButton(button) }
                    }
                } else {
                    if buttonDown.remove(d1) != nil, mapping.buttonModes[button] == "hold" { enqueue("up \"\(button)\"") }
                }
            } else if kind == 0xb0, let knob = mapping.encoders.first(where: { $0.value == d1 })?.key {
                if mapping.relativeCC.contains(d1) {
                    let delta = d2 > 64 ? d2 - 128 : d2
                    if delta != 0 { enqueue("turn \(knob) \(delta)") }
                } else {
                    if let previous = lastCC[d1] {
                        let delta = d2 - previous
                        if delta != 0 { enqueue("turn \(knob) \(delta)"); fputs("bridge: CC \(d1) absolute \(previous)->\(d2), turn \(knob) \(delta)\n", stderr) }
                    }
                    lastCC[d1] = d2
                }
            }
            i += 3
        }
    }
}

let configPath = CommandLine.arguments.dropFirst().first ?? "midi-bridge/mapping.json"
let mappingURL = URL(fileURLWithPath: configPath).standardizedFileURL
let configData = try Data(contentsOf: mappingURL)
let mapping = try JSONDecoder().decode(Mapping.self, from: configData)
let bridge = Bridge(mapping, mappingURL: mappingURL)
var client = MIDIClientRef(); var input = MIDIPortRef()
MIDIClientCreate("KickEmulator MIDI Bridge" as CFString, nil, nil, &client)
MIDIOutputPortCreate(client, "Maschine Feedback" as CFString, &bridge.outputPort)
let destinationCount = MIDIGetNumberOfDestinations()
print("bridge: CoreMIDI output destinations: \(destinationCount)")
for index in 0..<destinationCount {
    let destination = MIDIGetDestination(index); var name: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(destination, kMIDIPropertyName, &name)
    let label = name?.takeRetainedValue() as String? ?? "MIDI Destination \(index)"
    print("[out \(index)] \(label)")
    if bridge.outputDestination == 0 && (mapping.outputDevice == label || (mapping.outputDevice == nil && label.localizedCaseInsensitiveContains("Maschine"))) {
        bridge.outputDestination = destination
        print("bridge: LED feedback output selected: \(label)")
    }
}
if bridge.outputDestination == 0 { fputs("No Maschine MIDI output destination found; button LED feedback is disabled.\n", stderr) }
MIDIInputPortCreate(client, "Maschine Input" as CFString, { packetList, refCon, _ in
    guard let refCon else { return }; let bridge = Unmanaged<Bridge>.fromOpaque(refCon).takeUnretainedValue()
    var packet = packetList.pointee.packet
    for _ in 0..<packetList.pointee.numPackets { bridge.receive(&packet); packet = MIDIPacketNext(&packet).pointee }
}, Unmanaged.passUnretained(bridge).toOpaque(), &input)
let count = MIDIGetNumberOfSources()
for index in 0..<count {
    let source = MIDIGetSource(index); var name: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(source, kMIDIPropertyName, &name)
    let label = name?.takeRetainedValue() as String? ?? "MIDI Source \(index)"
    print("[\(index)] \(label)")
    if mapping.device == nil || mapping.device == label { MIDIPortConnectSource(input, source, nil) }
}
guard count > 0 else { fputs("No MIDI sources found. Connect the Maschine in MIDI mode.\n", stderr); exit(1) }
let runBase = ProcessInfo.processInfo.environment["KICKEM_RUN_DIR"] ?? (ProcessInfo.processInfo.environment["KICKEM_CACHE"] ?? ProcessInfo.processInfo.environment["XDG_CACHE_HOME"] ?? NSHomeDirectory() + "/.cache") + "/kickem/run"
if let stateData = try? Data(contentsOf: URL(fileURLWithPath: runBase).appendingPathComponent("state.json")), let state = try? JSONSerialization.jsonObject(with: stateData) as? [String: Any] {
    if let panelLog = state["panel_log"] as? String { bridge.syncLEDs(panelLog) }
    if let kickLog = state["kick_log"] as? String { bridge.syncKickLog(kickLog) }
}
let timerQueue = DispatchQueue(label: "kickem.midi-bridge.timer", qos: .userInteractive)
let timer = DispatchSource.makeTimerSource(queue: timerQueue); timer.schedule(deadline: .now(), repeating: .milliseconds(20)); timer.setEventHandler { bridge.flush(); bridge.pollLEDs(); bridge.pollKickLog() }; timer.resume()
let mappingWatcher = DispatchSource.makeTimerSource(queue: timerQueue); mappingWatcher.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250)); mappingWatcher.setEventHandler { bridge.reloadMappingIfChanged() }; mappingWatcher.resume()
print("Listening; Ctrl-C to stop. Mapping: \(configPath)"); RunLoop.current.run()
