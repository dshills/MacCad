import SwiftUI
import MacCadCore
import MacCadSketch
import simd

struct CompoundControls {
    var angle = 0.0, steering = 0.0, pitch = 0.0, rpm = 6.0
    var playing = false
    var axes: FiveAxisMachine.Position?
    mutating func index(to station: Int, divisions: Int) throws {
        guard (2...3600).contains(divisions), (0...divisions).contains(station) else {
            throw MCPFailure("Choose 2–3600 divisions and a station from zero through that count.")
        }
        axes = nil
        playing = false
        angle = 360 * Double(station) / Double(divisions)
    }

    var channels: SIMD3<Double> { .init(angle, steering, pitch) }
}

extension SceneDocument {
    var canOpenCompound: Bool {
        guard canStartFeature, viewportSection == nil, blueprintSplit == nil, let rig = part.package.manifest.compoundMotion else { return false }
        let members = Set(part.assembledBodies.map(\.id))
        return rig.joints.allSatisfy { members.isSuperset(of: $0.bodies) }
    }

    func showCompound(_ controls: CompoundControls) {
        guard let rig = part.package.manifest.compoundMotion, compoundState != nil || canOpenCompound else { return }
        compoundPose = rig.pose(controls.channels, axes: controls.axes)
        compoundState = controls
        if !controls.playing {
            compoundTask?.cancel()
            compoundTask = nil
        } else if compoundTask == nil {
            compoundTask = Task { @MainActor [weak self] in
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                    guard let self, var state = self.compoundState, state.playing else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    state.angle += (now - last) * state.rpm * 6
                    last = now
                    self.showCompound(state)
                }
            }
        }
    }

    func closeCompound() { compoundTask?.cancel(); compoundTask = nil; compoundPose = [:]; compoundState = nil }
}

struct CompoundMotionPanel: View {
    @CurrentWorkspaceStyle private var style
    @ObservedObject var document: SceneDocument
    @State private var divisions = 37

    private func indexRow(_ current: CompoundControls) -> some View {
        let count = min(max(divisions, 2), 3600)
        let step = Int((current.angle.truncatingRemainder(dividingBy: 360) * Double(count) / 360).rounded())
        let position = (step + count) % count
        func move(_ direction: Int) {
            var state = current
            let station = (position + direction + count) % count
            guard (try? state.index(to: station, divisions: divisions)) != nil else { return }
            document.showCompound(state)
        }
        return HStack {
            Text("Divisions")
            TextField("Count", value: $divisions, format: .number.grouping(.never)).frame(width: 55)
            Button("Previous", systemImage: "chevron.left") { move(-1) }
            Button("Next cut", systemImage: "chevron.right") { move(1) }
            Text(String(format: "Pitch %.5f°", 360 / Double(count))).monospacedDigit()
            Spacer()
        }.disabled(current.playing)
    }

    private func value(_ key: WritableKeyPath<CompoundControls, Double>) -> Binding<Double> {
        Binding(get: {
            let input = document.compoundState?[keyPath: key] ?? 0
            return key == \.angle ? input.remainder(dividingBy: 360) : input
        }, set: { new in
            guard var state = document.compoundState else { return }
            if key == \.angle {
                state.playing = false
                state.axes = nil
                state.angle += new - state.angle.remainder(dividingBy: 360)
            } else if (key == \.pitch || key == \.steering) && document.part.package.manifest.compoundMotion?.hasAlmanac == true {
                state[keyPath: key] = new.rounded()
            } else { state[keyPath: key] = new }
            document.showCompound(state)
        })
    }

    private func control(_ name: String, _ key: WritableKeyPath<CompoundControls, Double>,
                         _ range: ClosedRange<Double>, suffix: String = "°") -> some View {
        let binding = value(key)
        return HStack(spacing: 6) {
            Text(name)
            Slider(value: binding, in: range).accessibilityLabel(name)
            Text("\(Int(binding.wrappedValue.rounded()))\(suffix)").monospacedDigit().frame(minWidth: 42, alignment: .trailing)
        }
    }

    private func machineRow(_ machine: FiveAxisMachine, _ rig: CompoundMotion, _ current: CompoundControls) -> some View {
        let position = current.axes ?? machine.programmed(current.angle)
        let tcp = machine.forward(position, rig: rig)
        return VStack(spacing: 4) {
            HStack {
                ForEach(0..<5, id: \.self) { i in
                    let letter = FiveAxisMachine.letters[i]
                    let value = Binding<Double>(get: { position.values[i] }, set: { v in
                        var p = position
                        p[keyPath: FiveAxisMachine.Position.keys[i]] = v
                        document.showCompound(.init(axes:p))
                    })
                    VStack(spacing: 0) {
                        Text(String(format:"%@ %.2f%@",letter, value.wrappedValue, i < 3 ? " mm" : "°")).monospacedDigit()
                        Slider(value:value, in:machine.lower.values[i]...machine.upper.values[i])
                            .accessibilityLabel("Jog \(letter)")
                    }
                }
            }
            HStack {
                Text(String(format:"Tool center in work coordinates    %.3f   %.3f   %.3f mm", tcp.workPoint.x,tcp.workPoint.y,tcp.workPoint.z))
                    .monospacedDigit()
                if tcp.singular { Label("C singularity",systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
            }.font(.caption)
        }
    }

    var body: some View {
        let isClock = document.part.package.manifest.compoundMotion?.hasAlmanac == true
        if let current = document.compoundState {
            VStack(spacing: 7) {
                HStack {
                    Button {
                        var next = current
                        next.axes = nil
                        next.playing.toggle()
                        document.showCompound(next)
                    } label: {
                        Label(current.playing ? "Pause" : "Play", systemImage: current.playing ? "pause.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent)
                    control("Speed", \.rpm, -30...30, suffix: " rpm")
                    Button("Reset") { document.showCompound(.init()) }
                    Button("Done") { document.closeCompound() }
                }
                HStack(spacing: 16) {
                    control("Drive", \.angle, -180...180)
                    if isClock {
                        control("Days", \.steering, -180...180, suffix: " d")
                        control("Years", \.pitch, -65...45, suffix: " y")
                    } else {
                        if let rig = document.part.package.manifest.compoundMotion,
                           let parent = rig.joints.first(where: { $0.pickup != nil })?.parent,
                           rig.joints[parent].ratios == SIMD3(0,1,0), let step = rig.joints[parent].stepDegrees {
                            let divisions = Int((360 / step).rounded())
                            let slot = (divisions - Int((current.steering / step).rounded())) % divisions
                            Menu("Station \(slot + 1)") {
                                ForEach(0..<divisions, id: \.self) { i in
                                    Button("Station \(i + 1)") {
                                        var state = current
                                        state.axes = nil
                                        state.angle = 0
                                        state.steering = (-Double(i) * step).remainder(dividingBy: 360)
                                        state.playing = false
                                        document.showCompound(state)
                                    }
                                }
                            }
                        } else {
                            control("Steer", \.steering, -180...180)
                        }
                        if document.part.package.manifest.compoundMotion?.machine == nil { control("Pitch", \.pitch, -65...45) }
                    }
                }
                if !isClock && !current.playing {
                    HStack {
                        let machine = document.part.package.manifest.compoundMotion?.machine
                        let stops = document.part.package.manifest.compoundMotion?.joints
                            .filter { $0.ratios == SIMD3(1,0,0) }.flatMap { $0.track?.map(\.phase) ?? [] } ?? []
                        let phases = stops + (machine?.path.map(\.phase) ?? [])
                        if !phases.isEmpty {
                            Menu("Cycle stops") {
                                ForEach(Set(phases).sorted(), id: \.self) { phase in
                                    Button("\(phase.formatted())°") {
                                        var state = current
                                        state.axes = nil
                                        state.angle = phase
                                        document.showCompound(state)
                                    }
                                }
                            }.fixedSize()
                        }
                        if let rig = document.part.package.manifest.compoundMotion, let machine {
                            machineRow(machine, rig, current)
                        } else { indexRow(current) }
                    }
                }
                if isClock {
                    let a = CompoundMotion.Almanac(current.channels)
                    Text(String(format: "%04d-%02d-%02d UTC   ·   Moon age %.1f d   ·   Equation of time %+.1f min",
                                a.year, a.month, a.day, a.moonAgeDays, a.equationMinutes)).monospacedDigit()
                }
            }.font(.callout).padding(.horizontal, 14).padding(.vertical, 8).background(style.ledger).tint(style.controlTint)
            Divider()
        } else if document.canOpenCompound {
            HStack {
                Button { document.showCompound(.init(playing: true)) } label: {
                    Label("Run Compound Motion", systemImage: "play.circle.fill")
                }.buttonStyle(.borderedProminent)
                Text(isClock ? "Play the movement or advance the calendar" : "Drive, steer and adjust pitch").foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal, 14).padding(.vertical, 6).background(style.ledger).tint(style.controlTint)
            Divider()
        }
    }
}
