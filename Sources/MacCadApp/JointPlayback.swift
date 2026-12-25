import SwiftUI
import MacCadCore
import MacCadSketch
import simd

struct JointPlayback {
    let motion: InteractiveMotion
    let crank: HandCrank?
    let slideOrigin: SIMD3<Double>?
    private(set) var position: Double
    private(set) var pose: [CADID: MotorDrive.Motion] = [:]
    var physics: PhysicsPlayground?
    var playing = false

    mutating func present(_ run: PhysicsPlayground) {
        physics = run
        pendingContact = nil
        stopAtContact = run.setup.stopAtContact
        contactBounds = run.stops
        move(to: run.wrapped(run.position))
        if run.position == run.limits.lowerBound || run.position == run.limits.upperBound {
            contact = run.stops[run.position > motion.saved]
            if contact?.status == .clear { contact = nil }
        }
        for rotor in run.rotors {
            let transform = MotorDrive.Motion.rotation(pivot: rotor.pivot, axis: rotor.axis,
                angle: (run.position - motion.saved) * rotor.gain)
            for id in rotor.bodies { pose[id] = transform }
        }
    }
    var speed = 1.0
    private var forward = true
    private(set) var camDegrees: Double?
    var stopAtContact = false
    var contact: InteractiveMotion.ContactLimit?
    var contactBounds: [Bool: InteractiveMotion.ContactLimit] = [:]
    var pendingContact: (target: Double, finish: Bool)?

    init(_ motion: InteractiveMotion, bodies: [EvaluatedBody]) {
        self.motion = motion
        position = motion.saved
        camDegrees = motion.cam?.riseAngle(at: motion.saved, limits: motion.limits)
        let axis = motion.axis.direction, origin = motion.axis.origin
        var radius = SIMD3<Double>.zero, center = origin, extent = 0.0
        var nut: SIMD3<Double>?
        for body in bodies where motion.members.contains(body.id) {
            let box = body.scene.properties
            let middle = (box.minimum + box.maximum) / 2
            if motion.translating.contains(body.id) {
                if nut == nil { nut = middle }
                continue
            }
            let projection = origin + axis * simd_dot(middle - origin, axis)
            let radial = middle - projection
            if !motion.angular && body.id == motion.primary { nut = middle }
            if simd_length_squared(radial) > simd_length_squared(radius) {
                radius = radial
                center = projection
            }
            let span = box.maximum - box.minimum
            let transverse = span * (SIMD3(repeating: 1) - simd_abs(axis))
            if transverse.max() / 2 > extent {
                extent = transverse.max() / 2
                if simd_length(radius) < extent * 0.25 { center = projection }
            }
        }
        if simd_length(radius) < extent * 0.25 || simd_length(radius) < 1e-7 {
            let reference = abs(axis.x) < 0.85 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
            radius = simd_normalize(reference - axis * simd_dot(reference, axis)) * max(0.001, extent)
        }
        crank = motion.angular ? HandCrank(center: center, axis: axis, radius: radius) : nil
        slideOrigin = nut
    }

    var delta: Double { position - motion.saved }
    var shift: Double { motion.axialPosition(position) - motion.axialPosition(motion.saved) }
    var atStop: Bool {
        physics?.setup.continuous != true && (position == motion.limits.lowerBound || position == motion.limits.upperBound)
    }
    var movingCount: Int {
        guard let physics, !physics.rotors.isEmpty else { return motion.members.count }
        return physics.rotors.reduce(0) { $0 + $1.bodies.count }
    }

    mutating func move(to value: Double) {
        let requested = motion.clamped(value)
        contact = nil
        if stopAtContact && requested != motion.saved {
            guard let bound = contactBounds[requested > motion.saved] else { return }
            position = bound.clamped(requested, from: motion.saved)
            if position != requested { contact = bound }
        } else {
            position = requested
        }
        pose = motion.pose(at: position)
        if let cam = motion.cam, let angle = camDegrees, abs(cam.position(atDegrees: angle, limits: motion.limits) - position) > 1e-10 {
            camDegrees = cam.riseAngle(at: position, limits: motion.limits)
        }
    }

    mutating func nextPosition(seconds: Double) -> Double {
        if let cam = motion.cam, let angle = camDegrees {
            // Keep the existing 12 second cycle. With contact checks enabled
            // visit both extrema even if a frame spans an entire short rise.
            var next = angle + seconds * speed * 30
            if stopAtContact {
                let turn = angle < cam.riseDegrees ? cam.riseDegrees : angle < cam.returnEnd ? cam.returnEnd : 360
                next = min(next, turn)
            }
            camDegrees = next.truncatingRemainder(dividingBy: 360)
            return cam.position(atDegrees: next, limits: motion.limits)
        }
        let distance = seconds * speed * motion.span / 6
        if stopAtContact {
            // Check every turnaround even if a frame spans both sides of it.
            let next = motion.clamped(position + (forward ? distance : -distance))
            if next == motion.limits.upperBound { forward = false }
            if next == motion.limits.lowerBound { forward = true }
            return next
        }
        let sample = motion.cycle(from: position, forward: forward, distance: distance)
        forward = sample.forward
        return sample.value
    }

    mutating func advance(seconds: Double) {
        move(to: nextPosition(seconds: seconds))
    }

    func label(_ value: Double, unit: LengthUnit) -> String {
        let displayed = motion.angular ? value * 180 / .pi : value / unit.multiplier
        let number = Dimensions.formatMeasurement(displayed, fractionDigits: motion.angular ? 1 : 4)
        return number + (motion.angular ? "°" : " \(unit.rawValue)")
    }

    func ring() -> HandCrank? {
        guard let crank else { return nil }
        let travel = motion.kind == .helical ? shift : 0
        return HandCrank(center: crank.center + travel * crank.axis, axis: crank.axis, radius: crank.radius)
    }

    func rail(_ camera: Camera, _ size: CGSize) -> BodyPlacementHandles.ProjectedAxis? {
        guard let slideOrigin, size.width > 0, size.height > 0,
              abs(simd_dot(SIMD3<Double>(camera.eyeDirection), motion.axis.direction)) < 0.995 else { return nil }
        let matrix = ViewportClip.preciseTransform(camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center))
        let anchor = matrix * SIMD4(slideOrigin + motion.axis.direction * shift - camera.center, 1)
        guard let start = ViewportClip.screenPoint(anchor, size: size, clipDepth: true) else { return nil }
        return .init(start: start, anchor: anchor, step: matrix * SIMD4(motion.axis.direction, 0), size: size)
    }
}

/// The camera and guide stay fixed for a pointer gesture. Integrating the signed
/// angle between samples allows multiple turns across the ±π branch cut.
struct JointPointerDrag {
    let id: CADID
    let startValue: Double
    func matches(_ playback: JointPlayback?) -> Bool {
        playback?.motion.id == id && playback?.motion.coordinate == state.motion.coordinate
    }

    private let state: JointPlayback
    private let camera: Camera
    private let size: CGSize
    private let rail: BodyPlacementHandles.ProjectedAxis?
    private var previous: CGPoint
    private var history: [(time: Double, value: Double)] = []
    mutating func releaseSpeed(at time: Double) -> Double {
        history.removeAll { time - $0.time > 0.100 }
        let prior = history.first
        history.append((time, value))
        guard let run = state.physics, let prior, time - prior.time > 0.005 else { return 0 }
        let cap = run.angular ? 50.0 : 2000.0
        return min(cap, max(-cap, (value - prior.value) / (time - prior.time)))
    }
    private var value: Double

    init?(state: JointPlayback, cursor: CGPoint, camera: Camera, size: CGSize, picked: () -> CADID?) {
        let guide = state.rail(camera, size)
        let directRail = guide.map { axis in
            let offset = SIMD2(cursor.x - axis.start.x, cursor.y - axis.start.y)
            return abs(simd_dot(offset, axis.direction)) <= 78 &&
                abs(offset.x * axis.direction.y - offset.y * axis.direction.x) <= 13
        } ?? false
        let directRing = state.ring()?.hitTest(cursor, camera: camera, size: size) == true
        let body = directRail || directRing ? nil : picked()
        let linear = directRail || body.map { state.motion.translating.contains($0) || (!state.motion.angular && state.motion.members.contains($0)) } == true
        if linear {
            guard guide?.coordinate(at: cursor) != nil else { return nil }
            rail = guide
        } else {
            guard directRing || body.map(state.motion.members.contains) == true,
                  let ring = state.ring(), ring.ring(camera: camera, size: size) != nil,
                  ring.angle(from: cursor, to: cursor, camera: camera, size: size) != nil else { return nil }
            rail = nil
        }
        self.state = state
        self.camera = camera
        self.size = size
        id = state.motion.id
        startValue = state.physics?.position ?? state.position
        value = startValue
        previous = cursor
    }

    mutating func update(at point: CGPoint) -> Double {
        defer { previous = point }
        let delta: Double
        if let rail {
            guard let p = rail.coordinate(at: previous), let q = rail.coordinate(at: point) else { return value }
            delta = (q - p) * (state.motion.angular ? 2 * .pi / state.motion.lead : 1)
        } else {
            guard let angle = state.ring()?.angle(from: previous, to: point, camera: camera, size: size) else { return value }
            delta = angle
        }
        if let physics = state.physics {
            let range = physics.limits
            value = physics.setup.continuous ? value + delta : min(range.upperBound, max(range.lowerBound, value + delta))
        } else {
            value = state.motion.clamped(value + delta)
        }
        return value
    }
}

struct JointPlaybackOverlay: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera
    let playback: JointPlayback

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let lens = camera.value
            let rail = playback.rail(lens, size)
            let crank = playback.ring()
            let path = crank?.ring(camera: lens, size: size)
            let matrix = lens.matrix(aspect: Float(max(size.width, 1) / max(size.height, 1)), relativeTo: lens.center)
            let accent = playback.atStop || playback.contact != nil ? Color.orange : Color.cyan
            ZStack(alignment: .topLeading) {
                if let path, let crank, let knob = lens.screenPoint(crank.point(playback.delta), matrix: matrix, size: size) {
                    Path(path).stroke(.black.opacity(0.6), lineWidth: 5)
                    Path(path).stroke(accent, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                    if let start = lens.screenPoint(crank.point(0), matrix: matrix, size: size) {
                        Circle().stroke(.white, lineWidth: 2).frame(width: 10, height: 10).position(start)
                    }
                    Path { p in
                        let sweep = max(-2 * .pi, min(2 * .pi, playback.delta))
                        for i in 0...80 {
                            guard let pt = lens.screenPoint(crank.point(sweep * Double(i) / 80), matrix: matrix, size: size) else { return }
                            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                    }.stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    knobView(knob, accent)
                }
                if let rail {
                    let arrows = Path { p in
                        p.move(to: rail.screenPoint(at: -70)); p.addLine(to: rail.screenPoint(at: 70))
                        for sign in [-1.0, 1] {
                            let from = rail.screenPoint(at: 58 * sign)
                            for side in [-1.0, 1] {
                                p.move(to: rail.screenPoint(at: 70 * sign))
                                p.addLine(to: CGPoint(x: from.x + rail.direction.y * 6 * side, y: from.y - rail.direction.x * 6 * side))
                            }
                        }
                    }
                    arrows.stroke(.black.opacity(0.7), lineWidth: 5)
                    arrows.stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    knobView(rail.start, accent)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .allowsHitTesting(false).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: playback.playing ? "repeat" : "hand.draw").foregroundStyle(accent)
                    Text(playback.motion.name).lineLimit(1)
                    Text(playback.label(playback.position, unit: document.unit)).monospacedDigit().fontWeight(.semibold)
                }
                if let run = playback.physics {
                    Text(run.velocityLabel + "   ·   " + run.energyLabel)
                        .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                }
                if let contact = playback.contact {
                    Text(contact.status == .unresolved ? "Path unresolved · motion held" : "Contact stop").font(.caption).foregroundStyle(.orange)
                } else if path == nil && rail == nil {
                    Text("Orbit to see the motion axis or use the slider.").font(.caption)
                } else if playback.atStop {
                    Text("Travel limit reached").font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: max(130, size.width - 180), alignment: .leading)
            .padding(12).allowsHitTesting(false)
        }.clipped()
    }

    private func knobView(_ point: CGPoint, _ color: Color) -> some View {
        Circle().fill(color).overlay { Circle().stroke(.white, lineWidth: 2) }
            .frame(width: 16, height: 16).shadow(color: .black.opacity(0.65), radius: 3).position(point)
    }
}

/// One cam revolution, with exact transition samples so even a 1° rise
/// or short high dwell remains visible on a compact inspector.
private struct FollowerTrace: View {
    let cam: AssemblyJoint.Cam
    let degrees: Double

    var body: some View {
        Canvas { context, size in
            let w = size.width - 12, h = size.height - 14
            func point(_ angle: Double) -> CGPoint {
                CGPoint(x: 6 + w * angle / 360, y: 7 + h * (1 - cam.position(atDegrees: angle, limits: 0...1)))
            }
            for angle in [cam.riseDegrees, cam.returnStart, cam.returnEnd] {
                let x = point(angle).x
                context.strokeLine(.init(x: x, y: 5), .init(x: x, y: size.height - 5), color: .secondary.opacity(0.45), dash: [3, 3])
            }
            var pts: [CGPoint] = [point(0)]
            pts.reserveCapacity(163)
            for i in 1...80 { pts.append(point(cam.riseDegrees * Double(i) / 80)) }
            pts.append(point(cam.returnStart))
            for i in 1...80 { pts.append(point(cam.returnStart + cam.returnDegrees * Double(i) / 80)) }
            pts.append(point(360))
            let curve = Path.polyline(pts)
            context.fill(curve, with: .color(.cyan.opacity(0.13)))
            context.stroke(curve, with: .color(.cyan), lineWidth: 2)
            context.fill(.circle(center: point(degrees), radius: 4), with: .color(.orange))
        }
        .frame(height: 58)
        .background(Color.black.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
    }
}

struct JointPlaybackInspector: View {
    @ObservedObject var document: SceneDocument
    let playback: JointPlayback
    @State private var entry = ""
    @State private var warning: String?
    @FocusState private var editing: Bool
    @State private var sliding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: InteractiveMotion { playback.motion }
    private func label(_ value: Double) -> String { playback.label(value, unit: document.unit) }
    private func length(_ value: Double) -> String {
        Dimensions.formatMeasurement(value / document.unit.multiplier, fractionDigits: 4) + " " + document.unit.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if playback.physics != nil {
                    Label("Playground", systemImage: "waveform.path.ecg").font(.headline)
                } else { Label("Move Joint", systemImage: "hand.draw").font(.headline) }
                Spacer()
                Menu {
                    if motion.angular {
                        Button("Face the shaft") {
                            document.orient(to: Camera.angles(facing: motion.axis.direction), animated: !reduceMotion)
                        }
                    }
                    Button("View from the side") {
                        let axis = motion.axis.direction
                        let reference = abs(axis.z) > 0.9 ? SIMD3<Double>(0, -1, 0) : SIMD3<Double>(0, 0, 1)
                        let normal = simd_normalize(reference - axis * simd_dot(reference, axis))
                        document.orient(to: Camera.angles(facing: normal), animated: !reduceMotion)
                    }
                    Divider()
                    ForEach(document.part.package.manifest.savedCameraViews, id: \.id) { view in
                        Button(view.name) { document.recallPlaybackCamera(view.id) }
                    }
                } label: { Label("View", systemImage: "viewfinder") }
                    .fixedSize().help("Line up the axis or recall a saved camera")
            }
            Picker("Joint", selection: Binding(get: { motion.id }, set: { document.selectMovingJoint($0) })) {
                ForEach(document.jointChoices, id: \.id) { choice in Text(choice.name).tag(choice.id) }
            }.labelsHidden().frame(maxWidth: .infinity)
            if let joint = document.assemblyMotionJoints.first(where: { $0.id == motion.id }),
               !joint.kind.secondaryAxes.isEmpty {
                Picker("Axis", selection: Binding(get: { motion.coordinate }, set: {
                    document.selectMovingJoint(motion.id, coordinate: $0)
                })) {
                    ForEach(joint.movableCoordinates, id: \.self) { coordinate in
                        Text(joint.kind.axisLabel(coordinate)).tag(coordinate)
                    }
                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Motion axis")
                .help("Switching axes restores the saved pose. Apply first to keep a change.")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text(motion.kind.rawValue).fontWeight(.medium)
                        Spacer()
                        Text("\(playback.movingCount) moving").foregroundStyle(.secondary)
                    }
                    position
                    if let run = playback.physics {
                        PhysicsInspector(document: document, run: run, playback: playback)
                            .id(motion.id.description + (motion.coordinate?.rawValue ?? ""))
                    } else {
                        Button("Physics Playground", systemImage: "waveform.path.ecg") {
                            document.preparePhysics()
                        }.help("Drag and release this joint with gravity, inertia and spring return")
                        if let cam = motion.cam, let angle = playback.camDegrees {
                            LabeledContent("Cam follower", value: Dimensions.formatMeasurement(angle, fractionDigits: 1) + "°")
                                .monospacedDigit()
                            FollowerTrace(cam: cam, degrees: angle)
                        }
                        if let spring = motion.spring {
                            LabeledContent("Spring force", value: Dimensions.formatMeasurement(spring.force(at: playback.position), fractionDigits: 3) + " N")
                                .monospacedDigit()
                            LabeledContent("Stored energy", value: Dimensions.formatMeasurement(spring.energyJ(at: playback.position), fractionDigits: 5) + " J")
                                .monospacedDigit()
                        }
                        Toggle("Stop at contact", systemImage: "hand.raised", isOn: Binding(
                            get: { playback.stopAtContact }, set: { document.setJointContact($0) }))
                            .help("Reset to the saved position and check the path before moving. Hidden bodies are included.")
                        HStack {
                            Button(playback.playing ? "Pause" : "Cycle", systemImage: playback.playing ? "pause.fill" : "repeat",
                                   action: document.toggleJointCycle)
                                .help("Move back and forth between both limits. Pause to check the current position.")
                            Picker("Speed", selection: Binding(get: { playback.speed }, set: { document.setJointSpeed($0) })) {
                                ForEach([0.25, 0.5, 1, 2], id: \.self) { rate in
                                    Text(rate.formatted() + "×").tag(rate)
                                }
                            }.labelsHidden()
                        }
                        Text(motion.kind == .screw ? "Turn the ring or drag the nut along the arrow. Orbit by dragging the background." :
                             motion.angular ? "Drag the ring or a moving part to turn it. Drag the background to orbit." :
                             "Drag the arrow or a moving part along the joint axis. Drag the background to orbit.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Divider()
                        review
                    }
                    if let message = document.error { ErrorBanner(message: message) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
            }
            Divider()
            HStack {
                Button(playback.physics == nil ? "Cancel" : "Done", action: document.cancelAssemblyMotion).keyboardShortcut(.cancelAction)
                Button("Reset") { target(motion.saved) }
                    .disabled(playback.physics == nil && playback.delta == 0 && !playback.playing)
                Spacer(minLength: 0)
                if playback.physics == nil {
                    Button("Apply", action: document.applyAssemblyMotion)
                        .buttonStyle(.borderedProminent).disabled(!document.canApplyJointPosition || editing)
                } else {
                    Button("Move Joint") { document.leavePhysics() }.help("Restore the saved pose and return to Move Joint")
                }
            }
        }
        .padding(14)
        .onChange(of: motion.id) { _, _ in editing = false; entry = ""; warning = nil }
        .onChange(of: motion.coordinate) { _, _ in editing = false; entry = ""; warning = nil }
        .onChange(of: playback.position) { _, _ in
            if !editing { entry = ""; warning = nil }
        }
        .onChange(of: editing) { _, focused in
            if focused {
                if playback.playing { document.settleJoint() }
                entry = motion.angular ? Dimensions.formatAngle(playback.position) : Dimensions.format(playback.position, unit: document.unit)
            }
        }
    }

    private func target(_ value: Double) {
        editing = false
        warning = nil
        document.scrubJoint(to: value, finish: true)
    }

    private var position: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(label(playback.position)).font(.system(size: 24, weight: .medium, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                if playback.atStop { Text("Limit").foregroundStyle(.orange).fontWeight(.semibold) }
            }
            Slider(value: Binding(get: { playback.position }, set: { value in
                warning = nil
                document.scrubJoint(to: value, finish: !sliding)
            }), in: motion.limits, onEditingChanged: { active in
                sliding = active
                if active { editing = false; document.scrubJoint(to: playback.position) }
                else { document.settleJoint() }
            }) { Text("Joint position") }.labelsHidden()
            HStack {
                Button(label(motion.limits.lowerBound)) { target(motion.limits.lowerBound) }
                Spacer()
                Button(label(motion.limits.upperBound)) { target(motion.limits.upperBound) }
            }.buttonStyle(.link).font(.callout.monospacedDigit())
            let step = motion.angular ? Double.pi / 12 : 1
            HStack {
                Button("Decrease", systemImage: "minus") { target(playback.position - step) }
                    .labelStyle(.iconOnly).help("Decrease by \(label(step))")
                TextField(motion.angular ? "Angle (°)" : "Position (\(document.unit.rawValue))", text: $entry)
                    .focused($editing).onSubmit {
                        do {
                            let value = try motion.angular ? Dimensions.angle(entry) : Dimensions.length(entry, unit: document.unit)
                            guard motion.limits.contains(value) else {
                                warning = "Enter a value between \(label(motion.limits.lowerBound)) and \(label(motion.limits.upperBound))."
                                return
                            }
                            target(value)
                        } catch { warning = error.localizedDescription }
                    }
                Button("Increase", systemImage: "plus") { target(playback.position + step) }
                    .labelStyle(.iconOnly).help("Increase by \(label(step))")
            }
            if let warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            if motion.kind == .screw || motion.kind == .helical {
                LabeledContent(motion.kind == .screw ? "Nut position" : "Axial offset",
                               value: length(motion.axialPosition(playback.position))).monospacedDigit()
            }
            LabeledContent("Saved", value: label(motion.saved)).foregroundStyle(.secondary)
        }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var review: some View {
        if let limit = playback.contact {
            if limit.status == .unresolved {
                Label("Path unresolved. Held at the last verified position.", systemImage: "questionmark.circle")
                    .foregroundStyle(.orange)
            } else {
                Label("Stopped before overlap", systemImage: "hand.raised.fill").foregroundStyle(.orange)
                Text(limit.pair.map { document.bodyDisplayNames.label(for: $0) }.joined(separator: " · "))
                    .font(.callout)
                if let gap = limit.gapMM { LabeledContent("Gap at stop", value: length(gap)) }
            }
        }
        if playback.pendingContact != nil {
            HStack { ProgressView().controlSize(.small); Text("Checking path…") }
        } else if document.isWorking {
            HStack { ProgressView().controlSize(.small); Text("Checking position…") }
        } else if let report = document.assemblyMotionInterference {
            if report.hasViolation {
                Label("Overlap at this position", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                ForEach(Array(report.overlaps.prefix(5).enumerated()), id: \.offset) { _, pair in
                    Text(document.bodyDisplayNames.label(for: pair.firstBodyID) + " · " + document.bodyDisplayNames.label(for: pair.secondBodyID))
                        .font(.callout)
                }
                if report.overlaps.count > 5 { Text("\(report.overlaps.count - 5) more pairs") }
            } else if report.isComplete {
                Label("No overlap at this position", systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if !report.isComplete { Label("Some pairs could not be checked.", systemImage: "questionmark.circle") }
        } else if document.error == nil {
            Label(playback.playing ? "Pause to check this position." : "Release to check this position.", systemImage: "eye")
        }
        Text(playback.stopAtContact ? "Motion stays inside verified travel from the saved position." :
             "To check the path between positions, use Assembly Motion → Check Travel.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
