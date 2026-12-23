import SwiftUI
import MacCadCore
import MacCadSketch
import simd

/// Edit an independent program draft. Checks use that same draft and never advance the workspace.
struct FactoryEditor: View {
    typealias Job = FactoryProgram
    enum Page: String, CaseIterable {
        case program = "Operations", stock = "Stock", grip = "Workholding", contacts = "Contacts", study = "Study"
        var icon: String {
            switch self {
            case .program: "timeline.selection"
            case .stock: "shippingbox"
            case .grip: "arrow.right.and.line.vertical.and.arrow.left"
            case .contacts: "scope"
            case .study: "chart.bar.xaxis"
            }
        }
    }
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var page: Page
    @State private var job: Job
    @State private var index = 0
    @State private var busy = false
    @State private var confirm = false
    @State private var message = ""
    @State private var filter = ""
    @State private var goal = Job.Goal.time
    @State private var options = [Job.Option]()
    @State private var results: FactoryCollision.Contacts?
    @State private var at: Double
    @State private var margin = 0.0
    @State private var other: CADID?
    @State private var first: CADID?
    @State private var sweep: FactoryCollision.Report?
    private let saved: Job?
    private let revision: UInt64
    private let cell: RobotCell?
    private let records: [BodyRecord]
    private let members: Set<CADID>

    init(document: SceneDocument) {
        self.document = document
        let model = document.part.package.manifest
        revision = model.revision; saved = model.factory; cell = model.robotCell
        let bodies = document.part.assembledBodies
        let ids = Set(bodies.map(\.id))
        members = ids
        let items = model.bodies.filter { ids.contains($0.id) }
        records = items
        let id = document.selectedBody.flatMap { ids.contains($0) ? $0 : nil } ?? items.first?.id ?? CADID()
        var steps = model.robotCell?.steps.prefix(128).enumerated().map { i,s in
            Job.Operation(name:s.name,station:"Machine",seconds:s.seconds,motion:i)
        } ?? []
        if steps.isEmpty { steps = [.init(name:"Pass 1",station:"Spindle",seconds:2)] }
        var initial = Job(body:id,blank:.init(diameter:60,length:50),origin:.zero,operations:steps)
        if saved == nil, let body = bodies.first(where:{ $0.id == id }) { Self.fit(body,to:&initial) }
        _job = State(initialValue:saved ?? initial)
        if let saved {
            do { _ = try saved.schedule(cell:model.robotCell,members:ids) }
            catch { _message = State(initialValue:error.localizedDescription) }
        }
        _page = State(initialValue:document.factoryEditorPage)
        _at = State(initialValue:document.factoryEditorTime)
    }

    private static func fit(_ body: EvaluatedBody, to job: inout Job) {
        let m = body.scene.mesh
        guard let p = m.vertices.first?.position else { return }
        var lo = p, hi = p
        for v in m.vertices { lo = simd_min(lo,v.position); hi = simd_max(hi,v.position) }
        let size = hi-lo
        let center = m.origin + (lo+hi)/2
        let axes: [Job.Point] = [[1,0,0],[0,1,0],[0,0,1]]
        for i in [2,0,1] where !m.cylindricalFaceKeys.isEmpty {
            let x = size[(i+1)%3], y = size[(i+2)%3]
            guard abs(x-y) < 0.001 * max(x,y) else { continue }
            job.axis = axes[i]; job.radial = axes[(i+1)%3]
            job.origin = center-job.axis*(size[i]*0.5)
            job.blank = .init(diameter:max(x,y),length:size[i])
            return
        }
        job.origin = center-[0,0,size.z/2]; job.axis = [0,0,1]; job.radial = [1,0,0]
        job.blank = .init(width:size.x,depth:size.y,length:size.z)
    }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Label("Digital Factory",systemImage:"gearshape.2.fill").font(.title2.bold())
                Text("Setup").foregroundStyle(.secondary)
                Spacer()
                Text("\(job.operations.count) operations").foregroundStyle(.secondary)
                if let duration = try? job.schedule(cell:cell,members:members).seconds {
                    Text(String(format:"%.2f s",duration)).monospacedDigit()
                }
            }.padding(16)
            Divider()
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:6) {
                    ForEach(Page.allCases,id:\.self) { p in
                        Button { page = p } label: {
                            Label(p.rawValue,systemImage:p.icon).frame(maxWidth:.infinity,alignment:.leading)
                                .padding(9).contentShape(Rectangle())
                                .background(p == page ? Color.accentColor.opacity(0.2) : Color.clear,in:RoundedRectangle(cornerRadius:7))
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    Text("WORKPIECE").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(title(job.body)).lineLimit(2)
                    Text(job.blank.diameter == nil ? "Rectangular blank" : "Round billet").font(.caption).foregroundStyle(.secondary)
                    Text(String(format:"%.2f cm³",job.blank.initialVolumeMM3/1000)).font(.title3.monospacedDigit().bold())
                        .foregroundStyle(style.valid)
                }.padding(14).frame(width:178).background(.quaternary.opacity(0.25))
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        switch page {
                        case .program: programPage
                        case .stock: stockPage
                        case .grip: gripPage
                        case .contacts: contactsPage
                        case .study: studyPage
                        }
                    }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.disabled(busy)
            Divider()
            HStack {
                if saved != nil { Button(role:.destructive) { confirm = true } label:{ Image(systemName:"trash") }.help("Remove the program") }
                if busy { ProgressView().controlSize(.small) }
                Text(message.isEmpty ? "mm · degrees · seconds" : message).font(.caption).lineLimit(3).textSelection(.enabled)
                Spacer()
                Button("Check draft") { save(preview:true) }.disabled(busy)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(saved == job ? "Open Preview" : "Apply & Preview") { save() }.keyboardShortcut(.defaultAction).disabled(busy)
            }.padding(14)
        }.frame(width:840,height:604)
        .alert("Remove Digital Factory setup?",isPresented:$confirm) {
            Button("Remove",role:.destructive) { save(remove:true) }
            Button("Cancel",role:.cancel) {}
        }.onChange(of:job) { _,_ in options = []; results = nil; sweep = nil; message = "" }
        .onChange(of:page) { _,next in if next == .study { compare() } }
        .onAppear { if page == .study { compare() } }
    }

    private func title(_ id: CADID) -> String { records.first { $0.id == id }?.name ?? id.description }
    private func value(_ label: String, _ field: Binding<Double>) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            TextField(label,value:field,format:.number.precision(.fractionLength(0...6))).labelsHidden()
                .multilineTextAlignment(.trailing).frame(width:85)
        }
    }
    private func vector(_ label: String, _ field: Binding<Job.Point>) -> some View {
        HStack {
            Text(label).frame(width:102,alignment:.leading)
            ForEach(0..<3,id:\.self) { j in
                value(["X","Y","Z"][j],Binding(get:{field.wrappedValue[j]},set:{field.wrappedValue[j] = $0}))
            }
        }
    }
    private func maybe<T>(_ field: Binding<T?>, _ fallback: T) -> Binding<T> {
        Binding(get:{field.wrappedValue ?? fallback},set:{field.wrappedValue = $0})
    }
    private func optional(_ label: String, _ field: Binding<Double?>, _ initial: Double) -> some View {
        HStack {
            Toggle(label,isOn:Binding(get:{field.wrappedValue != nil},set:{field.wrappedValue = $0 ? initial : nil}))
            if field.wrappedValue != nil { value("",maybe(field,initial)) }
        }
    }

    private var programPage: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("Step",selection:$index) {
                    ForEach(job.operations.indices,id:\.self) { i in Text("\(i+1)  \(job.operations[i].name)").tag(i) }
                }
                Button { job.operations.swapAt(index,index-1); index -= 1 } label:{ Image(systemName:"arrow.up") }.disabled(index == 0)
                Button { job.operations.swapAt(index,index+1); index += 1 } label:{ Image(systemName:"arrow.down") }.disabled(index+1 == job.operations.count)
                Button { guard job.operations.count > 1, job.operations.indices.contains(index) else { return }; job.operations.remove(at:index); index = min(index,job.operations.count-1) } label:{ Image(systemName:"minus") }.disabled(job.operations.count == 1)
                Button("Add",systemImage:"plus") {
                    job.operations.insert(.init(name:"Pass \(job.operations.count+1)",station:"Spindle",seconds:1),at:index+1); index += 1
                }.disabled(job.operations.count >= 128)
            }
            if let plan = try? job.schedule(cell:cell,members:members), plan.slots.indices.contains(index) {
                FactoryTrack(program:job,schedule:plan,seconds:plan.slots[index].start).frame(height:24)
            }
            if job.operations.indices.contains(index) {
                let i = index, current = job.operations[i]
                let op = Binding<Job.Operation>(get:{job.operations.indices.contains(i) ? job.operations[i] : current},
                    set:{ if job.operations.indices.contains(i) { job.operations[i] = $0 } })
                HStack {
                    TextField("Name",text:op.name)
                    TextField("Station",text:op.station)
                    value("Time",op.seconds)
                }
                if let cell {
                    Picker("Robot Cell motion",selection:op.motion) {
                        Text("No movement").tag(Int?.none)
                        ForEach(cell.steps.indices,id:\.self) { k in Text(cell.steps[k].name).tag(Optional(k)) }
                    }
                }
                Toggle("Start alongside the preceding station",isOn:maybe(op.parallel,false)).disabled(index == 0 && op.wrappedValue.parallel != true)
                HStack {
                    TextField("Wait for signal",text:signal(op.waitFor))
                    TextField("Send on completion",text:signal(op.emit))
                    Picker("Jaws",selection:op.clamp) {
                        Text("Maintain").tag(Bool?.none)
                        Text("Clamp").tag(Optional(true)); Text("Release").tag(Optional(false))
                    }.frame(width:158)
                }
                Divider()
                operation(op)
                interfaceControls(op)
            }
        }
    }
    private func signal(_ field: Binding<String?>) -> Binding<String> {
        Binding(get:{field.wrappedValue ?? ""},set:{field.wrappedValue = $0.isEmpty ? nil : $0})
    }

    @ViewBuilder private func operation(_ op: Binding<Job.Operation>) -> some View {
        let kind = op.wrappedValue.cut?.kind.rawValue ?? (op.wrappedValue.probe == nil ? "move" : "probe")
        Picker("Process",selection:Binding(get:{kind},set:{ setOperation($0,op) })) {
            Text("Move").tag("move")
            ForEach(FactoryStock.Kind.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
            Text("Probe").tag("probe")
        }.pickerStyle(.segmented)
        if let cut = op.wrappedValue.cut, let tool = op.wrappedValue.tool {
            let c = maybe(op.cut,cut), t = maybe(op.tool,tool)
            let mill = cut.kind == .mill || cut.kind == .drill
            Text(mill ? "Tool-tip XYZ measured from the blank base." : "X is radius. Set Y to zero and Z along the spindle.").font(.caption).foregroundStyle(.secondary)
            vector("Start",c.start)
            vector("End",c.end)
            if cut.kind != .face && cut.kind != .thread {
                Toggle("Match end diameter to design rim",isOn:maybe(op.verifyEndDiameter,false))
                    .help("Compare with a circular edge of the selected body at this station in the stock frame.")
            }
            if mill { value("Cutter radius",c.radius) }
            if cut.kind == .thread { HStack { value("Pitch",maybe(c.pitch,1)); value("Depth",maybe(c.depth,0.4)) } }
            HStack { TextField("Tool",text:t.name); value("Diameter",t.diameter); value("Reach",t.reach) }
            HStack { optional("Inside radius",t.cornerRadius,5); optional("Access width",t.accessWidth,16) }
        } else if let probe = op.wrappedValue.probe {
            let p = maybe(op.probe,probe)
            TextField("Filter sensor bodies",text:$filter)
            chooseBody("Measuring face",p.sensor,empty:"Local ray")
            if probe.sensor != nil {
                Text("The leading face sets the origin. Enter the measuring direction at home in world axes.").font(.caption)
            }
            if probe.sensor == nil { vector("Ray origin",p.start) }
            vector("Direction",p.direction)
            HStack { value("Nominal distance",p.nominal); value("Tolerance",p.tolerance) }
        } else if op.wrappedValue.cut != nil {
            Button("Specify cutter") { op.wrappedValue.tool = .init(name:"Cutter",reach:30,diameter:8) }
        }
    }
    private func setOperation(_ name: String,_ op: Binding<Job.Operation>) {
        let z = job.blank.length, r = job.dimensions.x/2
        op.wrappedValue.probe = nil
        op.wrappedValue.cut = nil
        op.wrappedValue.tool = nil
        op.wrappedValue.verifyEndDiameter = nil
        if name == "probe" {
            op.wrappedValue.probe = .init(start:[0,0,z+5],direction:[0,0,-1],nominal:5,tolerance:0.05)
        } else if let kind = FactoryStock.Kind(rawValue:name) {
            var c = FactoryStock.Cut(kind:kind,start:[r*0.9,0,z],end:[r*0.9,0,z*0.2])
            switch kind {
            case .face: c.start = [r,0,z*0.95]; c.end = [0,0,z*0.95]
            case .mill,.drill: c.start = [0,0,z]; c.end = [0,0,z*0.5]; c.radius = 4
            case .thread: c.pitch = 1; c.depth = 0.4
            case .bore: c.start.x = r*0.4; c.end.x = r*0.4
            case .groove: c.start.z = z*0.6; c.end.z = z*0.5
            case .turn: break
            }
            op.wrappedValue.cut = c
            op.wrappedValue.tool = .init(name:name.capitalized,reach:40,diameter:8)
        }
    }

    private var stockPage: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Stock at home").font(.headline)
            Text("Select a blank, then check its size and zero pose. Fit estimates a principal-axis blank from the selected body's bounds.").foregroundStyle(.secondary)
            TextField("Filter bodies",text:$filter)
            HStack {
                Picker("Body",selection:$job.body) {
                    ForEach(records.filter { $0.id == job.body || filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { r in
                        Text(r.name).tag(r.id)
                    }
                }
                Button("Fit") {
                    if let body = document.part.assembledBodies.first(where:{ $0.id == job.body }) { Self.fit(body,to:&job) }
                }
            }
            Picker("Shape",selection:Binding(get:{job.blank.diameter != nil},set:{ round in
                let s = job.dimensions
                job.blank = round ? .init(diameter:s.x,length:s.z) : .init(width:s.x,depth:s.y,length:s.z)
            })) { Text("Cylinder").tag(true); Text("Block").tag(false) }.pickerStyle(.segmented)
            HStack {
                if job.blank.diameter != nil { value("Diameter",maybe($job.blank.diameter,60)) }
                else { value("Width",maybe($job.blank.width,60)); value("Depth",maybe($job.blank.depth,60)) }
                value("Length", $job.blank.length)
            }
            if let diameter = job.blank.diameter {
                optional("Tube inside diameter", $job.blank.insideDiameter, diameter * 0.75)
                optional("Minimum turned wall", $job.blank.minimumWallMM, 1)
            }
            vector("Base center",$job.origin); vector("Spindle Z",$job.axis); vector("Radial X",$job.radial)
            Divider()
            Toggle("Check minimum starting allowance",isOn:Binding(get:{job.finishedSize != nil},set:{ on in
                job.finishedSize = on ? job.dimensions : nil; job.allowance = on ? 0 : nil
            }))
            if let size = job.finishedSize {
                vector("Finished size",maybe($job.finishedSize,size))
                value("Per side in X and Y, one end in Z",maybe($job.allowance,0))
            }
        }
    }
    private var gripPage: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Automatic centering").font(.headline)
            Text("Bind the inward slides defined in Robot Cell. Equal travel keeps the stock datum centered. Set Clamp and Release on the corresponding operations.").foregroundStyle(.secondary)
            Picker("Fixture",selection:Binding(get:{job.fixture?.kind},set:{ k in
                job.fixture = k.map { kind in
                    let count = kind == .chuck ? 3 : 2
                    return Job.Fixture(kind:kind,slides:Array(0..<count),opening:(kind == .viseY ? job.dimensions.y : job.dimensions.x)+20,
                                       engagement:8,minimumGrip:5)
                }
            })) {
                Text("None").tag(Job.Fixture.Kind?.none)
                Text("Three-jaw chuck").tag(Optional(Job.Fixture.Kind.chuck))
                Text("Vise X").tag(Optional(Job.Fixture.Kind.viseX))
                Text("Vise Y").tag(Optional(Job.Fixture.Kind.viseY))
            }.pickerStyle(.segmented)
            if let f = job.fixture {
                let fixture = maybe($job.fixture,f)
                HStack {
                    value("Opening",fixture.opening)
                    value("Grip",fixture.engagement)
                    value("Minimum",fixture.minimumGrip)
                }
                if let cell, cell.slides.count >= f.slides.count {
                    ForEach(f.slides.indices,id:\.self) { j in
                        Picker("Jaw \(j+1)",selection:Binding(get:{ f.slides[j] },set:{ i in
                            if job.fixture?.slides.indices.contains(j) == true { job.fixture?.slides[j] = i }
                        })) {
                            ForEach(cell.slides.indices,id:\.self) { i in Text(cell.slides[i].name).tag(i) }
                        }
                    }
                } else { Text("Add a Robot Cell slide for each jaw first.").foregroundStyle(style.invalid) }
                if let g = try? job.schedule(cell:cell,members:members).grip {
                    HStack {
                        Text(g.surface)
                        Spacer()
                        Text(String(format:"Travel %.2f mm per jaw",g.travelMM)).bold().monospacedDigit()
                    }.padding(12).background(style.valid.opacity(0.1),in:RoundedRectangle(cornerRadius:9))
                    Text(String(format:"Engagement %.2f mm · Margin %+.2f mm",g.contactMM,g.marginMM))
                        .foregroundStyle(g.marginMM >= 0 ? style.valid : style.invalid)
                }
            }
        }
    }

    @State private var interfaceKind = Job.Interface.Kind.support
    @State private var outward = Job.Point(0,0,1)
    @State private var minimum = 1.0
    @State private var tolerance = 0.01
    private func label(_ id: CADID) -> String { records.first { $0.id == id }?.name ?? "Missing body" }
    private func interfaceControls(_ op: Binding<Job.Operation>) -> some View {
        DisclosureGroup("Required connections at end of step (\(op.wrappedValue.interfaces?.count ?? 0))") {
            let rows = op.wrappedValue.interfaces ?? []
            ForEach(rows.indices,id:\.self) { j in
                let row = rows[j]
                HStack {
                    Text(row.kind.rawValue.capitalized)
                    Text(label(row.first) + " → " + (row.second.map(label) ?? "Turned stock"))
                    Spacer()
                    Text(String(format:"± %.3f mm",row.tolerance))
                    Button("Remove") {
                        guard op.wrappedValue.interfaces?.indices.contains(j) == true else { return }
                        op.wrappedValue.interfaces?.remove(at:j)
                    }
                }
            }
            let pad = interfaceKind == .grip || interfaceKind == .seat
            Picker("Check",selection:$interfaceKind) {
                ForEach(Job.Interface.Kind.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }.pickerStyle(.segmented)
            TextField("Filter bodies",text:$filter)
            chooseBody(pad ? "Flat pad" : "First", $first,empty:"Select body")
            if pad {
                Text("Point from the spindle toward the pad in world axes. Only a straight, unthreaded land counts.").font(.caption)
                vector("Outward",$outward)
                value("Minimum contact length",$minimum)
            } else { chooseBody("Second",$other,empty:"Select body") }
            HStack {
                value("Gap tolerance",$tolerance)
                Button("Require connection") {
                    guard let first else { return }
                    let pin = Job.Interface(kind:interfaceKind,first:first,second:pad ? nil : other,
                        normal:pad ? outward : nil,tolerance:tolerance,engagement:pad ? minimum : nil)
                    op.wrappedValue.interfaces = rows + [pin]
                }.disabled(first == nil || (pad ? first == job.body : other == nil || other == first))
            }
        }
    }

    private func chooseBody(_ label:String, _ field:Binding<CADID?>,empty:String = "All") -> some View {
        Picker(label,selection:field) {
            Text(empty).tag(CADID?.none)
            ForEach(records.filter { $0.id == field.wrappedValue || filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) {
                Text($0.name).tag(Optional($0.id))
            }
        }
    }
    private var contactsPage: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Solid clearance").font(.headline)
            Text("Checks the original uncut solids, including hidden parts. Cutting tools can touch the raw blank. Allow only intended interfaces.").foregroundStyle(.secondary)
            TextField("Find bodies",text:$filter)
            HStack { chooseBody("A",$first); chooseBody("B",$other) }
            HStack {
                value("Gap", $margin); value("Pose (s)", $at)
                Button("List contacts") { checkContacts(sweeping:false) }
                Button("Sweep") { checkContacts(sweeping:true) }
            }
            if let a = first, let b = other, a != b {
                Button("Allow this pair") { allow(a,b) }
            }
            if let sweep {
                Text("Sweep · \(sweep.status.rawValue) · \(sweep.probes) probes").font(.headline)
                    .foregroundStyle(sweep.status == .clear ? style.valid : style.invalid)
                Text(String(format:"Checked through %.4f s · time tolerance %.4f s",sweep.clearThroughSeconds,sweep.timeToleranceSeconds)).font(.caption)
                if let reason = sweep.reason { Text(reason) }
                if let h = sweep.hit { hit(h) }
            }
            if let result = results {
                Text("\(result.hits.count) contacts at \(result.seconds.formatted()) s").font(.headline)
                if let reason = result.reason { Text(reason).foregroundStyle(style.invalid) }
                ForEach(result.hits.indices,id:\.self) { i in hit(result.hits[i]) }
            }
            Divider()
            Text("Intentional contacts · \(job.contacts?.count ?? 0)").font(.headline)
            ForEach(job.contacts ?? [],id:\.self) { pair in
                HStack {
                    Text("\(title(pair.first)) ↔ \(title(pair.second))")
                    Spacer()
                    Button("Remove") { job.contacts?.removeAll { $0 == pair } }
                }
            }
        }
    }
    private func allow(_ a:CADID,_ b:CADID) {
        let item = FactoryCollision.Pair(first:min(a,b),second:max(a,b))
        let list = job.contacts ?? []
        if !list.contains(where: { Set([$0.first,$0.second]) == [a,b] }) { job.contacts = list+[item] }
    }
    private func hit(_ h: FactoryCollision.Hit) -> some View {
        HStack {
            Text("\(title(h.first)) ↔ \(title(h.second))")
            Text(String(format:"%.4f s · %.3f mm³ overlap",h.seconds,h.overlapMM3)).monospacedDigit().font(.caption)
            Spacer()
            Button("Allow") { allow(h.first,h.second) }
        }
    }
    private func checkContacts(sweeping: Bool) {
        busy = true; message = "Checking uncut solids…"; sweep = nil; results = nil
        Task {
            defer { busy = false }
            do {
                let plan = try job.schedule(cell:cell,members:members)
                let selected = Set([first,other].compactMap { $0 })
                let pairs = selected.count == 2 ? [FactoryCollision.Pair(first:selected.min()!,second:selected.max()!)] : []
                if sweeping {
                    sweep = try await FactoryCollision.check(in:document.part,cell:plan.machine,clearanceMM:margin,
                        selected:selected,pairs:pairs,allowed:job.contacts ?? [],budget:16384,using:document.geometry)
                } else {
                    results = try await FactoryCollision.contacts(in:document.part,cell:plan.machine,seconds:at,
                        clearanceMM:margin,selected:selected,allowed:job.contacts ?? [],using:document.geometry)
                }
                message = sweeping ? "Completed the programmed sweep." : "Listed contacts involving either chosen body."
            } catch { message = error.localizedDescription }
        }
    }

    private var studyPage: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("Rank by",selection:$goal) {
                    Text("Cycle time").tag(Job.Goal.time)
                    Text("Waste").tag(Job.Goal.waste)
                    Text("Tool changes").tag(Job.Goal.toolChanges)
                }.pickerStyle(.segmented).onChange(of:goal) { _,_ in compare() }
                Button("Compare") { compare() }
            }
            Text("Compares the draft, the same operations run in series and the saved setup. Assumes external inputs arrive. Check solid contacts separately.").font(.caption).foregroundStyle(.secondary)
            ForEach(options,id:\.index) { option in
                HStack {
                    Text(["Draft","Serial","Saved"][option.index]).bold().frame(width:58,alignment:.leading)
                    if let s = option.study {
                        Text(String(format:"%.2f s    %.2f cm³ removed    %d tool changes",s.seconds,s.wasteMM3/1000,s.toolChanges)).monospacedDigit()
                        Spacer()
                        Text(option.feasible ? "Pass" : "Review").foregroundStyle(option.feasible ? style.valid : style.invalid)
                    } else { Text(option.failure ?? "Check setup").foregroundStyle(style.invalid) }
                }.padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
            }
            if let s = options.first(where: { $0.index == 0 })?.study {
                Text(String(format:"Draft · %d tools · %.2f s saved",s.tools.count,s.savedSeconds)).font(.headline)
                Text(String(format:"%.2f cm³ initial · %.2f cm³ remaining",s.initialMM3/1000,s.remainingMM3/1000))
                Text("\(s.volumeMethod) · \(s.resolution) sectors").font(.caption).foregroundStyle(.secondary)
                if !s.requiredSignals.isEmpty { Text("External inputs · \(s.requiredSignals.joined(separator:", "))") }
                ForEach(s.issues.indices,id:\.self) { i in
                    let issue = s.issues[i]
                    HStack {
                        VStack(alignment:.leading) {
                            Text(issue.message).foregroundStyle(style.invalid)
                            Text(issue.correction).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let j = issue.index, job.operations.indices.contains(j) { Button(job.operations[j].name) { index = j; page = .program } }
                    }
                }
                if !s.connections.isEmpty {
                    Text("Required connections · step endpoints").font(.headline)
                    ForEach(s.connections.indices,id:\.self) { j in
                        let row = s.connections[j]
                        HStack {
                            Image(systemName:row.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(row.passed ? style.valid : style.invalid)
                            Text(job.operations.indices.contains(row.index) ? job.operations[row.index].name : "Step")
                            Text(label(row.first) + " → " + label(row.second)).lineLimit(1)
                            Spacer()
                            Text(row.gapMM.map { String(format:"Gap %.3f", $0) } ?? "Off land")
                            if let width = row.engagementMM { Text(String(format:"Contact %.2f",width)) }
                            if let overlap = row.overlapMM3, overlap > 0 { Text(String(format:"Overlap %.3f mm³",overlap)) }
                        }.font(.caption).monospacedDigit()
                    }
                }
                ForEach(s.readings,id:\.index) { r in
                    HStack {
                        Text(r.name); Spacer()
                        Text(r.measuredMM.map { String(format:"%.3f mm", $0) } ?? "Miss")
                        Text(String(format:"Target %.3f ± %.3f",r.nominalMM,r.toleranceMM))
                        Image(systemName:r.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(r.passed ? style.valid : style.invalid)
                    }.monospacedDigit()
                }
            }
        }
    }
    private func compare() {
        busy = true
        var series = job
        for i in series.operations.indices { series.operations[i].parallel = false }
        let variants = [job,series] + (saved.map { [$0] } ?? [])
        let cell = self.cell, bodies = document.part.assembledBodies, geometry = document.geometry, goal = self.goal
        Task {
            defer { busy = false }
            do {
                options = try await Task.detached { try await Job.compareMeasured(variants,cell:cell,bodies:bodies,using:geometry,goal:goal) }.value
            } catch { message = error.localizedDescription }
        }
    }
    private func save(preview:Bool = false,remove:Bool = false) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await document.saveFactory(remove ? nil : job,at:revision,preview:preview)
                if preview { message = "Setup validated. Use Study to check the process." }
                else { dismiss(); if !remove { document.openFactory() } }
            } catch { message = error.localizedDescription }
        }
    }
}
