import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// MOD-97…102. Keep all cross-references in one draft until Apply. The preview
/// diagram uses the authored zero pose or the selected step's end coordinates.
@MainActor
struct RobotSetupEditor: View {
    private enum Page: String, CaseIterable {
        case arm = "Arm", slides = "Slides", loads = "Workpieces", lines = "Cables & hoses"
        case obstacles = "Keepouts", steps = "Sequence"

        var icon: String {
            switch self {
            case .arm: "point.3.connected.trianglepath.dotted"
            case .slides: "arrow.left.and.right"
            case .loads: "shippingbox"
            case .lines: "cable.connector"
            case .obstacles: "cube.transparent"
            case .steps: "timeline.selection"
            }
        }
        var item: String {
            switch self {
            case .arm: "Joint"
            case .slides: "Slide"
            case .loads: "Workpiece"
            case .lines: "Line"
            case .obstacles: "Keepout"
            case .steps: "Step"
            }
        }
        var hint: String {
            switch self {
            case .arm: "Build the chain from base to tool. Set each pivot and axis in the home position."
            case .slides: "Move a door, jaw or shuttle along an axis. Attach it to ground or a moving link."
            case .loads: "Group the solids that travel together. Assign a pickup or release at the end of a step."
            case .lines: "Attach the connectors, add through-clamps and set a bend limit in millimeters."
            case .obstacles: "Reserve a box around a fixture. Motion checks compare it with the link radii."
            case .steps: "Set the end pose for each move. Each step starts where the previous one ends."
            }
        }
    }

    let document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var cell: RobotCell
    @State private var revision: UInt64
    @State private var page = Page.arm
    @State private var selections = [Page: Int]()
    @State private var message = ""
    @State private var checked = false
    @State private var busy = false
    @State private var removing = false
    private let records: [BodyRecord]
    private let existing: Bool

    init(document: SceneDocument) {
        self.document = document
        let manifest = document.part.package.manifest
        _revision = State(initialValue:manifest.revision)
        existing = manifest.robotCell != nil
        let ids = Set(document.part.assembledBodies.map(\.id))
        records = manifest.bodies.filter { ids.contains($0.id) }
        let selected = document.selectedBody.flatMap { ids.contains($0) ? $0 : nil } ?? records.first?.id
        let base = RobotKinematics.Joint(name:"Base", pivot:.zero, axis:[0,0,1], lower:-180, upper:180, radius:5)
        let initial = RobotCell(arm:.init(joints:[base], toolTip:[100,0,0]), links:[selected.map { [$0] } ?? []])
        _cell = State(initialValue:manifest.robotCell ?? initial)
    }

    private func names(_ section: Page) -> [String] {
        switch section {
        case .arm: cell.arm.joints.map(\.name)
        case .slides: cell.slides.map(\.name)
        case .loads: cell.loads.map(\.name)
        case .lines: cell.routes.map(\.name)
        case .obstacles: cell.obstacles.map(\.name)
        case .steps: cell.steps.map(\.name)
        }
    }
    private var carriers: [String] { names(.arm) + names(.slides) }
    private var index: Int { selections[page] ?? 0 }
    private var assigned: Set<CADID> {
        Set(cell.links.joined()).union(cell.slides.flatMap(\.bodies)).union(cell.loads.flatMap(\.bodies))
    }
    private var hasRoom: Bool {
        switch page {
        case .arm: cell.links.count < 12
        case .slides: cell.slides.count < 32
        case .loads: cell.loads.count < 64
        case .lines: cell.routes.count < 16
        case .obstacles: cell.obstacles.count < 128
        case .steps: cell.steps.count < 256
        }
    }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Label("Robot Cell", systemImage:"move.3d").font(.title2.bold())
                Text("Setup").foregroundStyle(style.secondary)
                Spacer()
                Text("\(assigned.count) of \(records.count) bodies assigned").font(.callout)
                Divider().frame(height:14)
                Text(cell.duration, format:.number.precision(.fractionLength(0...2))) + Text(" s")
            }.monospacedDigit().padding(16)
            Divider()
            HStack(spacing:0) {
                sidebar
                Divider()
                VStack(alignment:.leading, spacing:12) {
                    Text(page.hint).foregroundStyle(style.secondary).font(.callout).fixedSize(horizontal:false, vertical:true)
                    let items = names(page)
                    navigator(items)
                    Divider()
                    if items.indices.contains(index) {
                        ScrollView {
                            VStack(alignment:.leading,spacing:14) {
                                inspector(index)
                            }.frame(maxWidth:.infinity, alignment:.leading).padding(2)
                        }.id("\(page.rawValue)-\(index)")
                    } else {
                        ContentUnavailableView("Add a \(page.item.lowercased())", systemImage:page.icon,
                            description:Text(page.hint))
                    }
                }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            footer
        }
        .frame(width:850, height:min(625, max(505, (NSScreen.main?.visibleFrame.height ?? 765)-118)))
        .background(style.window).foregroundStyle(style.ink)
        .tint(style.controlTint).disabled(busy).interactiveDismissDisabled(busy)
        .onChange(of:cell) { message = ""; checked = false }
        .alert("Remove Robot Cell?", isPresented:$removing) {
            Button("Remove",role:.destructive) { save(remove:true) }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Remove the motion setup and sequence from this document. The modeled bodies will stay in place.")
        }
    }

    private var sidebar: some View {
        VStack(spacing:10) {
            let step = page == .steps && cell.steps.indices.contains(index) ? cell.steps[index] : nil
            let line = page == .lines && cell.routes.indices.contains(index) ? cell.routes[index].route : nil
            RobotDiagram(arm:cell.arm, step:step, route:line, activeJoint:page == .arm ? index : nil)
                .frame(maxHeight:155)
            ForEach(Page.allCases,id:\.self) { item in
                Button {
                    page = item
                } label: {
                    HStack {
                        Image(systemName:item.icon).frame(width:20)
                        Text(item.rawValue)
                        Spacer()
                        Text("\(names(item).count)").monospacedDigit().font(.caption.bold())
                    }
                    .padding(.horizontal,10).frame(height:30).contentShape(Rectangle())
                    .background(style.linear.opacity(item == page ? 0.14 : 0), in:RoundedRectangle(cornerRadius:7))
                }.buttonStyle(.plain).foregroundStyle(item == page ? style.linear : style.ink)
                    .accessibilityAddTraits(item == page ? .isSelected : [])
            }
            Spacer(minLength:0)
        }.padding(12).frame(width:210).background(style.ledger)
    }

    private var footer: some View {
        HStack(spacing:12) {
            if existing {
                Button("Remove setup", systemImage:"trash", role:.destructive) { removing = true }
                    .labelStyle(.iconOnly).help("Remove Robot Cell and keep the modeled solids")
            }
            if busy { ProgressView().controlSize(.small) }
            if message.isEmpty {
                Text("Coordinates in mm · Rotations in degrees").foregroundStyle(style.secondary)
            } else {
                Text(message).foregroundStyle(checked ? style.valid : style.invalid).lineLimit(3).help(message)
            }
            Spacer(minLength:0)
            Button("Check") { save(preview:true) }.help("Validate this draft without changing the model")
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(document.part.package.manifest.robotCell == cell ? "Open Preview" : "Apply & Preview") { save() }
                .keyboardShortcut(.defaultAction)
        }.padding(14)
    }

    private func navigator(_ items: [String]) -> some View {
        HStack {
            if !items.isEmpty {
                let section = page
                Picker(page.item, selection:Binding(get:{ selections[section] ?? 0 }, set:{ selections[section] = $0 })) {
                    ForEach(items.indices,id:\.self) { i in Text("\(i+1)   \(items[i])").tag(i) }
                }.frame(maxWidth:.infinity,alignment:.leading)
                if page == .steps {
                    Button("Move earlier", systemImage:"arrow.up") { moveStep(-1) }.disabled(index == 0)
                        .labelStyle(.iconOnly).help("Move earlier")
                    Button("Move later", systemImage:"arrow.down") { moveStep(1) }.disabled(index+1 == items.count)
                        .labelStyle(.iconOnly).help("Move later")
                }
                Button("Remove \(page.item)",systemImage:"minus.circle") { removeItem() }
                    .labelStyle(.iconOnly).disabled(page == .arm && items.count == 1).help("Remove \(page.item)")
            } else { Spacer() }
            Button("Add \(page.item)",systemImage:"plus") { add() }.disabled(!hasRoom)
        }
    }

    @ViewBuilder private func inspector(_ i: Int) -> some View {
        switch page {
        case .arm:
            if let joint = $cell.arm.joints.safeItem(i), let ids = $cell.links.safeItem(i) {
                TextField("Joint name",text:joint.name).font(.headline)
                Picker("Joint type", selection:joint.kind) {
                    Text("Revolute").tag(RobotKinematics.Kind.revolute)
                    Text("Prismatic").tag(RobotKinematics.Kind.prismatic)
                }.pickerStyle(.segmented)
                vector("Pivot", joint.pivot)
                vector("Axis", joint.axis)
                limits(joint.lower, joint.upper, joint.wrappedValue.kind == .revolute ? "°" : "mm")
                field("Link radius",joint.radius,"mm")
                bodies(ids)
                Divider()
                vector("Tool tip", $cell.arm.toolTip)
                Text("The tool point follows the final joint. Link radii define the space to check around each link.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
        case .slides:
            if let slide = $cell.slides.safeItem(i) {
                let joints = names(.arm)
                TextField("Slide name",text:slide.name).font(.headline)
                Picker("Mounted on", selection:slide.parent) {
                    Text("Ground").tag(Int?.none)
                    ForEach(joints.indices,id:\.self) { j in Text(joints[j]).tag(Optional(j)) }
                }
                vector("Axis",slide.axis)
                limits(slide.lower,slide.upper,"mm")
                bodies(slide.bodies)
            }
        case .loads:
            if let load = $cell.loads.safeItem(i) {
                TextField("Workpiece name",text:load.name).font(.headline)
                vector("Center",load.center)
                optionalField("Check tool pickup within",load.pickupTolerance,defaultValue:2)
                bodies(load.bodies)
            }
        case .steps: if let step = $cell.steps.safeItem(i) { stepEditor(step) }
        case .lines: if let line = $cell.routes.safeItem(i) { lineEditor(line) }
        case .obstacles:
            if let box = $cell.obstacles.safeItem(i) {
                TextField("Keepout name",text:box.name).font(.headline)
                vector("Minimum",box.minimum)
                vector("Maximum",box.maximum)
                Text("Axis-aligned bounds in the home position. Each line can also have its own keepouts.")
                    .font(.callout).foregroundStyle(style.secondary)
            }
        }
    }

    private func bodies(_ ids: Binding<[CADID]>) -> some View {
        RobotBodyPicker(records:records, unavailable:assigned.subtracting(ids.wrappedValue), selection:ids)
    }

    private func field(_ title: String, _ value: Binding<Double>, _ unit: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength:4)
            DecimalTextField(title:title,value:value,width:105)
            Text(unit).foregroundStyle(style.secondary).frame(width:26,alignment:.leading)
        }
    }

    private func limits(_ lower: Binding<Double>, _ upper: Binding<Double>, _ unit: String) -> some View {
        HStack(spacing:20) {
            field("Minimum", lower, unit)
            field("Maximum", upper, unit)
        }
    }

    private func optionalField(_ title: String, _ value: Binding<Double?>, defaultValue: Double) -> some View {
        HStack {
            Toggle(title,isOn:Binding(get:{ value.wrappedValue != nil },
                                    set:{ value.wrappedValue = $0 ? defaultValue : nil }))
            if let number = Binding(value) { field("",number,"mm").accessibilityLabel(title) }
        }
    }

    private func vector(_ label: String, _ value: Binding<RobotCell.Point>) -> some View {
        HStack(spacing:8) {
            Text(label).frame(width:86,alignment:.leading)
            ForEach(0..<3,id:\.self) { i in
                let axis = ["X","Y","Z"][i]
                Text(axis).font(.caption.bold()).foregroundStyle(style.linear)
                DecimalTextField(title:"\(label) \(axis)",value:Binding(get:{ value.wrappedValue[i] },
                                                                      set:{ value.wrappedValue[i] = $0 }))
            }
        }
    }

    private func carrier(_ label: String, _ value: Binding<Int>) -> some View {
        let options = carriers
        return Picker(label, selection:value) {
            Text("Ground").tag(-1)
            ForEach(options.indices,id:\.self) { i in Text(options[i]).tag(i) }
        }
    }

    private func signal(_ label: String, _ value: Binding<String?>) -> some View {
        HStack {
            Text(label)
            TextField("Optional signal",text:Binding(get:{ value.wrappedValue ?? "" },set:{ value.wrappedValue = $0.isEmpty ? nil : $0 }))
                .accessibilityLabel(label)
        }
    }

    @ViewBuilder private func stepEditor(_ step: Binding<RobotCell.Step>) -> some View {
        HStack {
            TextField("Step name",text:step.name).font(.headline)
            field("Duration",step.seconds,"s")
        }
        HStack {
            signal("Wait for", step.waitFor)
            signal("Emit at end", step.emit)
        }
        Text("Leave signals blank for an uninterrupted move. Signals remain set for the rest of the cycle.")
            .font(.caption).foregroundStyle(style.secondary)
        if !cell.loads.isEmpty {
            HStack {
                let loads = names(.loads)
                Picker("At end",selection:Binding(get:{ step.wrappedValue.load ?? -1 },set:{ i in
                    step.wrappedValue.load = i < 0 ? nil : i
                    step.wrappedValue.carrier = i < 0 ? nil : cell.links.count-1
                })) {
                    Text("No transfer").tag(-1)
                    ForEach(loads.indices,id:\.self) { i in Text(loads[i]).tag(i) }
                }
                if let target = Binding(step.carrier) { carrier("To",target) }
            }
        }
        Divider()
        Text("End position").font(.headline)
        let arm = cell.arm.joints
        let slides = cell.slides
        ForEach(arm.indices,id:\.self) { i in
            if let position = step.values.safeItem(i) {
                field(arm[i].name, position, arm[i].kind == .revolute ? "°" : "mm")
            }
        }
        ForEach(slides.indices,id:\.self) { i in
            if let travel = step.slides.safeItem(i) { field(slides[i].name,travel,"mm") }
        }
    }

    @ViewBuilder private func lineEditor(_ line: Binding<RobotCell.Line>) -> some View {
        let route = line.route
        HStack {
            TextField("Line name",text:line.name).font(.headline)
            Picker("Type",selection:route.kind) {
                Text("Cable").tag(RobotRouting.Kind.cable)
                Text("Hose").tag(RobotRouting.Kind.hose)
            }.labelsHidden().pickerStyle(.segmented).frame(width:180)
        }
        HStack(spacing:20) {
            field("Line radius",route.radiusMM,"mm")
            field("Bend radius",route.bendRadiusMM,"mm")
        }
        HStack(spacing:20) {
            field("Clearance",route.clearanceMM,"mm")
            field("Service slack",route.slackMM,"mm")
        }
        let solved = Result { try route.wrappedValue.solve() }
        optionalField("Fixed cut length",route.lengthMM,defaultValue:(try? solved.get().lengthMM) ?? 100)
        switch solved {
        case .success(let result):
            Text(result.warnings.first ?? "Home route   \(result.requiredMM.formatted(.number.precision(.fractionLength(1)))) mm   ·   With slack   \(result.lengthMM.formatted(.number.precision(.fractionLength(1)))) mm")
                .foregroundStyle(result.feasible ? style.valid : style.invalid).font(.callout).monospacedDigit()
        case .failure(let error): Text(error.localizedDescription).foregroundStyle(style.invalid)
        }
        Divider()
        let points = route.wrappedValue.anchors
        ForEach(points.indices,id:\.self) { i in
            let end = i == points.count-1
            if let parent = line.parents.safeItem(i), let point = route.anchors.safeItem(i) {
                HStack {
                    carrier(i == 0 ? "Start" : end ? "End" : "Clamp \(i)",parent)
                    if !end {
                        Button("Insert clamp", systemImage:"plus") {
                            var updated = line.wrappedValue
                            guard updated.route.anchors == points, updated.parents.count == points.count else { return }
                            updated.route.anchors.insert((points[i]+points[i+1])/2, at:i+1)
                            updated.parents.insert(-1,at:i+1)
                            line.wrappedValue = updated
                        }.disabled(points.count >= 32)
                    }
                    if i > 0 && !end {
                        Button("Remove clamp",systemImage:"minus.circle") {
                            var updated = line.wrappedValue
                            guard updated.route.anchors == points, updated.parents.count == points.count else { return }
                            updated.route.anchors.remove(at:i); updated.parents.remove(at:i)
                            line.wrappedValue = updated
                        }.labelStyle(.iconOnly)
                    }
                }
                vector("Position",point)
            }
        }
        Divider()
        DisclosureGroup("Line keepouts (\(route.wrappedValue.obstacles.count))") {
            VStack(alignment:.leading,spacing:10) { lineObstacles(route.obstacles) }
                .padding(.top,8)
        }
    }

    @ViewBuilder private func lineObstacles(_ boxes: Binding<[RobotRouting.Obstacle]>) -> some View {
        HStack {
            Text("Route around these boxes independently of the arm.").font(.callout).foregroundStyle(style.secondary)
            Spacer()
            let armBoxes = cell.obstacles
            Menu("Add keepout") {
                Button("New box") {
                    boxes.wrappedValue.append(.init(name:"Keepout", minimum:[40,-10,-10], maximum:[60,10,10]))
                }
                if !armBoxes.isEmpty {
                    Divider()
                    ForEach(armBoxes.indices,id:\.self) { k in
                        let box = armBoxes[k]
                        Button("Copy \(box.name)") {
                            boxes.wrappedValue.append(.init(name:box.name, minimum:box.minimum, maximum:box.maximum))
                        }
                    }
                }
            }.fixedSize().disabled(boxes.wrappedValue.count >= 64)
        }
        ForEach(boxes.wrappedValue.indices,id:\.self) { i in
            if let box = boxes.safeItem(i) {
                HStack {
                    TextField("Name",text:box.name)
                    Button("Remove box",systemImage:"minus.circle") {
                        if boxes.wrappedValue.indices.contains(i) { boxes.wrappedValue.remove(at:i) }
                    }.labelStyle(.iconOnly)
                }
                vector("Minimum",box.minimum)
                vector("Maximum",box.maximum)
            }
        }
    }

    private func save(preview: Bool = false, remove: Bool = false) {
        busy = true
        checked = false
        message = ""
        Task {
            defer { busy = false }
            do {
                try await document.saveRobotCell(remove ? nil : cell, at:revision, preview:preview)
                if preview { checked = true; message = "Setup validated. Run the motion study to check clearances." }
                else {
                    dismiss()
                    if !remove { document.openRobot() }
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func add() {
        let existingNames = names(page)
        var suffix = existingNames.count+1
        while existingNames.contains("\(page.item) \(suffix)") { suffix += 1 }
        let name = "\(page.item) \(suffix)"
        let tip = cell.arm.toolTip
        switch page {
        case .arm:
            let boundary = cell.links.count
            shiftCarriers(from:boundary,by:1)
            cell.arm.joints.append(.init(name:name,pivot:tip,axis:[0,1,0],lower:-90,upper:90,radius:5))
            cell.arm.toolTip += [50,0,0]
            cell.links.append([])
            for j in cell.steps.indices { cell.steps[j].values.append(0) }
        case .slides:
            cell.slides.append(.init(name:name,bodies:[],parent:nil,axis:[1,0,0],lower:0,upper:100))
            for j in cell.steps.indices { cell.steps[j].slides.append(0) }
        case .loads:
            cell.loads.append(.init(name:name,bodies:[],center:tip,pickupTolerance:2))
        case .obstacles:
            cell.obstacles.append(.init(name:name,minimum:tip+[25,-10,-10],maximum:tip+[45,10,10]))
        case .lines:
            let route = RobotRouting(anchors:[tip-[100,0,0],tip],slackMM:5)
            cell.routes.append(.init(name:name,route:route,parents:[-1,cell.links.count-1]))
        case .steps:
            let last = cell.steps.last
            cell.steps.append(.init(name:name,seconds:1,values:last?.values ?? cell.home,slides:last?.slides ?? cell.neutral))
        }
        selections[page] = existingNames.count
    }

    private func moveStep(_ delta: Int) {
        let i = index
        guard cell.steps.indices.contains(i), cell.steps.indices.contains(i+delta) else { return }
        cell.steps.swapAt(i,i+delta)
        selections[page] = i+delta
    }

    /// Link indices precede slide indices in the shared carrier namespace.
    private func shiftCarriers(from start: Int, by delta: Int) {
        for j in cell.routes.indices {
            cell.routes[j].parents = cell.routes[j].parents.map { $0 >= start ? $0+delta : $0 }
        }
        for j in cell.steps.indices {
            if let c = cell.steps[j].carrier, c >= start { cell.steps[j].carrier = c+delta }
        }
        for j in cell.slides.indices {
            if let p = cell.slides[j].parent, p >= start { cell.slides[j].parent = p+delta }
        }
    }

    private func removeItem() {
        let i = index
        guard names(page).indices.contains(i), page != .arm || cell.links.count > 1 else { return }
        switch page {
        case .arm, .slides:
            let c = page == .arm ? i : cell.links.count+i
            if cell.steps.contains(where:{ $0.carrier == c }) || cell.slides.contains(where:{ $0.parent == c })
                || cell.routes.contains(where:{ $0.parents.contains(c) }) {
                checked = false; message = "Reassign the dependent step, slide or line before removing this carrier."
                return
            }
            shiftCarriers(from:c+1,by:-1)
            if page == .arm {
                cell.arm.joints.remove(at:i)
                cell.links.remove(at:i)
                for j in cell.steps.indices { cell.steps[j].values.remove(at:i) }
            } else {
                cell.slides.remove(at:i)
                for j in cell.steps.indices { cell.steps[j].slides.remove(at:i) }
            }
        case .loads:
            if cell.steps.contains(where:{ $0.load == i }) {
                checked = false; message = "Remove this workpiece’s transfers from the sequence first."
                return
            }
            for j in cell.steps.indices {
                if let k = cell.steps[j].load, k > i { cell.steps[j].load = k-1 }
            }
            cell.loads.remove(at:i)
        case .steps: cell.steps.remove(at:i)
        case .lines: cell.routes.remove(at:i)
        case .obstacles: cell.obstacles.remove(at:i)
        }
        selections[page] = max(0,min(i,names(page).count-1))
    }
}

private extension Binding {
    /// AppKit may read the old field once more when a selected item is removed.
    func safeItem<Element: Sendable>(_ index: Int) -> Binding<Element>? where Value == [Element] {
        let current = wrappedValue
        guard current.indices.contains(index) else { return nil }
        let old = current[index], count = current.count
        return Binding<Element>(get:{
            let items = wrappedValue
            return items.count == count ? items[index] : old
        },set:{ newValue in
            if wrappedValue.count == count { wrappedValue[index] = newValue }
        })
    }
}

private struct RobotBodyPicker: View {
    let records: [BodyRecord]
    let unavailable: Set<CADID>
    @Binding var selection: [CADID]
    @State private var open = false
    @State private var query = ""
    @State private var assignedOnly = false

    var body: some View {
        let selected = Set(selection)
        let names = records.lazy.filter { selected.contains($0.id) }.prefix(2).map(\.name)
        HStack {
            Image(systemName:"cube").foregroundStyle(.secondary)
            Text(selection.isEmpty ? "No bodies assigned" : names.joined(separator:", "))
                .lineLimit(1).truncationMode(.tail)
            if selection.count > 2 { Text("+\(selection.count-2)").foregroundStyle(.secondary) }
            Spacer()
            Button("Choose bodies…") { open = true }
                .popover(isPresented:$open) {
                    VStack(spacing:10) {
                        TextField("Find bodies by name",text:$query)
                        let items = records.filter { record in
                            !unavailable.contains(record.id) && (!assignedOnly || selected.contains(record.id))
                            && (query.isEmpty || record.name.localizedCaseInsensitiveContains(query))
                        }
                        HStack {
                            Toggle("Assigned only",isOn:$assignedOnly)
                            Spacer()
                            Text("\(items.count) available").foregroundStyle(.secondary)
                        }
                        List(items) { item in
                            Toggle(item.name, isOn:Binding(get:{ selected.contains(item.id) }, set:{ flag in
                                if flag { selection.append(item.id) }
                                else { selection.removeAll { $0 == item.id } }
                            }))
                        }
                        HStack {
                            Button("Add matches") { selection += items.map(\.id).filter { !selected.contains($0) } }
                                .disabled(items.isEmpty || assignedOnly || query.isEmpty)
                            Button("Clear") { selection = []; assignedOnly = false }.disabled(selection.isEmpty)
                            Spacer()
                            Button("Done") { open = false }.keyboardShortcut(.defaultAction)
                        }
                    }.padding(14).frame(width:360,height:365)
                }
        }
    }
}

private struct RobotDiagram: View {
    let arm: RobotKinematics
    let step: RobotCell.Step?
    let route: RobotRouting?
    let activeJoint: Int?
    @CurrentWorkspaceStyle private var style

    var body: some View {
        let preview = try? step.map { try arm.forward($0.values) }
        let armPoints = (preview?.pivots ?? arm.joints.map(\.pivot)) + [preview?.tip ?? arm.toolTip]
        let line = (try? route?.solve())?.points ?? route?.anchors
        let path = line ?? armPoints
        let marks = line == nil ? armPoints : route?.anchors ?? []
        let flat = path.first.flatMap { origin in
            (0..<3).first { axis in path.allSatisfy { abs($0[axis] - origin[axis]) < 1e-6 } }
        }
        let label = route != nil ? "Line at home" : step != nil && preview != nil ? "End pose" : "Home pose"
        VStack(alignment:.leading,spacing:4) {
            Text(label.uppercased()).font(.caption2.bold()).tracking(1.4).foregroundStyle(style.secondary)
            Canvas { context, size in
                func project(_ p: SIMD3<Double>) -> SIMD2<Double> {
                    switch flat {
                    case 0: [p.y,-p.z]
                    case 1: [p.x,-p.z]
                    case 2: [p.x,-p.y]
                    default: [p.x - p.y*0.53, -p.z + p.x*0.19 + p.y*0.37]
                    }
                }
                guard let origin = path.first else { return }
                var lo = project(origin), hi = lo
                for p in path {
                    lo = simd_min(lo,project(p)); hi = simd_max(hi,project(p))
                }
                let scale = min((size.width-24)/max(1,hi.x-lo.x), (size.height-20)/max(1,hi.y-lo.y))
                func screen(_ p: SIMD3<Double>) -> CGPoint {
                    let v = (project(p)-(lo+hi)/2)*scale
                    return CGPoint(x:size.width/2+v.x,y:size.height/2+v.y)
                }
                for x in stride(from:4.0,to:size.width,by:12) {
                    for y in stride(from:4.0,to:size.height,by:12) {
                        context.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.4,height:1.4)),with:.color(style.secondary.opacity(0.3)))
                    }
                }
                if let flat, let route {
                    for box in route.obstacles where box.minimum[flat] <= origin[flat] && box.maximum[flat] >= origin[flat] {
                        let a = screen(box.minimum), b = screen(box.maximum)
                        let rect = CGRect(x:min(a.x,b.x), y:min(a.y,b.y), width:abs(b.x-a.x), height:abs(b.y-a.y))
                        context.fill(Path(rect), with:.color(style.invalid.opacity(0.12)))
                        context.stroke(Path(rect), with:.color(style.invalid.opacity(0.7)), style:.init(lineWidth:1,dash:[3,2]))
                    }
                }
                var trace = Path()
                trace.addLines(path.map(screen))
                context.stroke(trace,with:.color(style.linear.opacity(0.2)),style:.init(lineWidth:8,lineCap:.round,lineJoin:.round))
                context.stroke(trace,with:.color(style.linear),style:.init(lineWidth:2.5,lineCap:.round,lineJoin:.round))
                for (i,p) in marks.enumerated() {
                    let c = screen(p)
                    let r: CGFloat = activeJoint == i ? 6 : 4
                    let disk = Path(ellipseIn:CGRect(x:c.x-r,y:c.y-r,width:2*r,height:2*r))
                    let accent = i == marks.count-1 ? style.valid : style.count
                    context.fill(disk,with:.color(activeJoint == i ? accent : style.paper))
                    context.stroke(disk,with:.color(accent),lineWidth:2)
                }
            }.clipped().accessibilityHidden(true)
        }.padding(10).background(style.paper,in:RoundedRectangle(cornerRadius:10))
    }
}
