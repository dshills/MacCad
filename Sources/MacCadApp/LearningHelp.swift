import Foundation

extension Notification.Name {
    static let learningHelpRequested = Notification.Name("MacCad.learningHelpRequested")
}

/// One offline source for the Help window, inspector hints and automation.
struct LearningHelpArticle: Codable, Identifiable, Hashable, Sendable {
    let id: String, title: String, category: String, summary: String
    let illustration: String, example: Int?
    let keywords: String
    let steps: [String], shortcuts: [String], recovery: [String]

    init(_ id: String, _ title: String, _ category: String, _ summary: String, _ illustration: String,
         _ example: Int?, _ keywords: String, _ steps: [String], _ recovery: [String], shortcuts: [String] = []) {
        self.id = id; self.title = title; self.category = category; self.summary = summary
        self.illustration = illustration; self.example = example; self.keywords = keywords
        self.steps = steps; self.recovery = recovery; self.shortcuts = shortcuts
    }
}

enum LearningHelp {
    static let articles: [LearningHelpArticle] = [
        .init("workspace", "Find your way around", "Getting started", "Inspect one part of a machine without losing your place in the assembly.", "workspace-monarch.png", 209, "workspace start navigation zoom orbit pan rotate camera lost view isolate sidebar", [
                "In Assembly, select Three jaw chuck. Choose Zoom To to frame the chuck.", "Drag the background to orbit, Shift-drag to pan and scroll to zoom at the pointer. Click the orientation cube to square up the view.", "Choose Isolate to hide neighboring parts. Exit Isolation and fit the whole model again."
              ], ["In a narrow window, switch between Navigator and Inspector above the list. Press ⌃⌘S if both are hidden."], shortcuts: ["⌘0   Fit visible geometry", "⇧⌘0   Fit selection", "⌃⌘S   Toggle sidebar"]),
        .init("virtual-production", "Virtual Production", "Analysis", "Replay manufacturing variation on measured faces and compare proposed tolerances.", "386-veloce.png", 386, "yield monte carlo motion clearance virtual production paired csv process spindle", [
            "Open Veloce. Choose Model → Virtual Production and run the Matched spacers study.",
            "Select Below minimum to see the spacer deviations. Turn on Check motion clearance and rerun to include the deflector gap.",
            "Lock the inner spacer, enable Optimize tolerances and compare the validated alternatives."
        ], ["Choose Edit face pairs in Stack to rebuild a missing dimension. A high simulated yield can still fail the worst-case check."]),
        .init("field-fit", "Field Fit · check a rim", "Scan Studio", "Adjust a proposed opening against the reference before making a test gauge.", "385-bronica-field-kit.png", 385, "field fit clearance seat gauge caliper rim bronica", [
            "Choose File → Scan Studio → Field Fit or press ⌘K and type Field Fit.",
            "In Bronica Field Kit, choose Use kit values. Compare the opening, depth and gap with the applied part. Check how much of the seat was sampled.",
            "Try an 8 mm inside radius. Inspect the limiting corner, then try the suggested radius. Review the proposed changes in Script Studio before applying."
        ], ["A proposal leaves the existing model alone. Verify the corners and the depth on the physical part with a gauge."]),
        .init("scan-studio", "Scan Studio · inspect a reference", "Part design", "Measure a point cloud or mesh, then design around the reference.", "385-bronica-field-kit.png", 385, "scan studio photogrammetry cloud mesh reference calibrate", [
            "Choose File → Scan Studio. Import a mesh or load the example’s rim reference.",
            "Check the units and scale against a known length. In Field Fit, compare the measured spans with the two reference rings."
        ], ["Use the measured span between two picked points to correct scale."]),
        .init("script-studio", "Script Studio · edit a recipe", "Part design", "Change dimensions in a saved Python design and compare the result before committing.", "384-fabrica.png", 384, "script studio python macro recipe batch", [
            "Choose Model → Script Studio. Review the source and interpreter before running Python.",
            "Choose Preview. In Fabrica, try increasing Between centers to 900 mm. Compare the proposed bed and tailstock with Current or Split.",
            "Choose Apply to keep the reviewed change. Undo restores the previous design."
        ], ["If the model changes during review, preview again before applying. Only run scripts you trust."]),
        .init("concept-studio", "Concept Studio · compare alternatives", "Part design", "Compare size and finish variations while keeping the original in view.", "383-galileo-mount.png", 383, "concept studio alternatives rank variants galileo appearance", [
            "Open Galileo Observatory Mount and choose Model → Concept Studio.",
            "Rank by volume. Select Expedition and compare the dew shield and counterweight with the original.",
            "Preview the concept and review the differences before applying."
        ], ["Check the warning on an unavailable concept. Refine the selection or choose a different candidate."]),
        .init("command-center", "Browse the command center", "Getting started", "Use ⌘K to find tools by task and see what they require.", "workspace-compact-search.png", nil, "find command center gallery examples guided tours workspace areas", [
            "Press ⌘K. Choose Design, Assemble, Analyze, Manufacture or Present to narrow the list. All restores the full list for the current workspace.",
            "Search for Python, Field Fit or a tool name. Use the arrows and Return to run a command. Escape dismisses the search.",
            "Choose Help → Example Gallery for a working project. Teach Me opens an editable copy with instructions."
        ], ["Finish the current sketch to return to solid modeling commands."]),
        .init("review-export", "Share a model in 3D", "Output", "Send a model to a phone or open a review in a browser.", "383-galileo-mount.png", 383, "export usdz iphone ar glb interactive 3d html augmented reality", [
            "Show the parts to include. Choose File → Export for iPhone AR for a tabletop view or File → Export USDZ for the model.",
            "Choose Export Interactive 3D for a browser review or Export GLB for a 3D asset."
        ], ["If export is unavailable, finish the current edit and show a solid."]),
        .init("shortcuts", "Keyboard shortcuts", "Getting started", "Search the design by name or find a command without hunting through menus.", "workspace-compact-search.png", nil, "keys hotkeys command palette keyboard shortcut cheat sheet keybindings", [
                "Use ⌘F to find a body, component or history item in the navigator.", "Use ⌘K to search commands. Try Hole in Solid, PDF for drawings or Dimensioned Rectangle while sketching.", "Select a result to read what it needs. Finish the current edit before switching tools."
              ], ["If typing changes a dimension instead, finish the field or click outside it first."], shortcuts: ["F1   Help for the current tool", "⌘K   Search commands", "⌘F   Search navigator", "⌘0   Fit all", "⇧⌘0   Fit selection", "⌃⌘S   Toggle sidebar", "⌘Z   Undo", "⇧⌘Z   Redo", "⌘S   Save"]),
        .init("sketch", "Sketch a plate with a centered hole", "Sketching", "Keep a circle centered as you change the width of the plate.", "driving-sketch.jpg", 1, "draw circle rectangle first part profile plane 2d sketch start square", [
                "In a new document, choose Top (XY). Open Precision tools → Dimensioned Rectangle.", "Set Lower left to X 0 and Y 0. Enter a width of 60 mm and a height of 40 mm. Click Add Dimensioned Rectangle.", "Enter 10 mm beside Centered Circle and click Centered Circle. Choose Finish & Model to preview an extrusion."
              ], ["Centered Circle needs the rectangle on its own. Undo any extra curves and try again."]),
        .init("constraints", "Constrain a sketch", "Sketching", "Control which points meet, which lines stay parallel and which lengths drive the result.", "driving-sketch.jpg", nil, "relations lock fix overconstrained coincident horizontal parallel endpoints solver conflicting dimensions", [
                "In Select, click one line. Choose Constrain → Horizontal and review the dashed original before applying.", "Shift-click two lines for Parallel, or pick two endpoints for Coincident.", "Turn on References near Fit. Select a length in parentheses and choose Make Driving to edit its value."
              ], ["For a conflict, cancel the trial and check for a driving dimension or relation that already fixes that movement.", "If the intended endpoints still move independently, select the points instead of the line bodies."]),
        .init("spatial", "Draw a 3D sketch", "Sketching", "Bend a handle through space while keeping its two attachment points fixed.", "258-bellini.webp", 258, "spatial route path stations spline wire 3d sketch", [
                "In Bellini, edit Walnut grip · Spine in History. For a new route use Model → 3D Sketch.", "Select station 3 and enter X 121, Y −99, Z 145 mm under Position. Inspect the solved coordinates.", "Apply to see the grip bow upward between the ferrules."
              ], ["If the drag plane looks like a line, orbit or switch between XY, XZ and YZ."]),
        .init("extrude", "Extrude or cut a profile", "Part design", "Give a flat outline depth or remove material from an existing body.", "01-first-plate.png", 1, "extrusion cut pocket subtract solid thickness push pull open profile", [
                "Finish a closed sketch. Select it in History and choose Extrude to make a solid, or Cut to remove material.", "Set the depth. For a cut, check the target and direction against the existing body.", "Preview and orbit. An inner circle should leave an open bore in an extruded plate. Apply when the depth looks right."
              ], ["If no region appears, edit the sketch and close any gaps between endpoints.", "For an empty cut, reverse the direction or increase depth until the preview intersects the target."]),
        .init("direct", "Edit a face on the model", "Part design", "Preview a thicker plate and check that its four counterbores follow the edit.", "direct-preview.png", 2, "distance diameter depth direct modeling drag resize faces overlay original", [
                "Click the top face of the mounting plate, away from the holes. Set Depth to 17 mm or drag the face.", "Preview and enable Overlay original. Expand Rebuilt with this edit to inspect the four seats.", "Cancel. Double-click the cylindrical wall of a wide seat and try a 14 mm counterbore diameter."
              ], ["If no dimension appears, select the face away from its edges or edit the owning feature in History."]),
        .init("shell", "Shell an enclosure", "Part design", "Hollow a solid and control the wall and floor thickness independently.", "04-rounded-aluminum-enclosure.png", 4, "shell hollow out solid body box housing case cavity thin wall walls open top", [
                "Select an uncut box and choose Model → Shell → Enclosure. To try the finished enclosure, edit Shell in History.", "Choose an Opening and set Wall Thickness. Enable Independent Floor Thickness for a heavier base.", "Choose Preview → Look at Opening. Compare cavity depth with stock depth before applying."
              ], ["If the cavity collapses, reduce the wall thickness and keep the floor shallower than the stock.", "For multiple openings or a sealed cavity, switch to General Offset. Inward holds the outside size."]),
        .init("rivoli", "Fit a lip and groove", "Part design", "Leave room for a locating lip around a removable cover.", "285-locating-lip.webp", 285, "rivoli tachometer shell enclosure rim tongue groove lip clearance fit mating cover lid", [
                "In Rivoli, recall Locating lip to lift the cover and screws.", "In Model → Parameters, change lip_width from 1.4 to 1.8 mm. Preview and apply.", "Recall Groove and edit Dial cover • Groove in History. The cut is now 2.2 mm wide, with 0.2 mm on each side."
              ], ["Use Shell → Enclosure on an end cap of a straight extrusion. Leave room for two shoulders inside the wall."]),
        .init("pick-face", "Choose a flat face", "Part design", "Start the tool, then choose its working surface.", "workspace-pick-face.png", 1, "planar pick surface use face sketch on face engrave text entry face", [
                "On First Plate, press ⌘K and run Hole, Sketch on Face or Engrave Text. A suitable selection skips the picker.",
                "Click a flat face on the model. For Hole, click where the drill should enter.",
                "Or select a body if needed, choose Top · +Z in the list and check the highlight. Choose Use Face."
              ], ["A missed click clears the proposed face. Click again or try a row.", "Press Escape while picking to keep the previous selection."]),
        .init("hole", "Drill a hole or bolt circle", "Part design", "Locate bores from a face and give fastener heads a flat or tapered seat.", "steel-flange.png", 3, "hole bore drill cut plate bolt circle pcd counterbore countersink blind", [
                "Choose Model → Hole and click a flat face at the drill center, or select a row and choose Use Face.", "Choose a diameter and depth. Use Counterbore for a flat seat or Countersink for a cone.", "For a flange, choose a bolt circle and set the pitch diameter and count. Preview every exit before applying."
              ], ["If a seat breaks through an edge, move the center inward or reduce the entrance diameter.", "If a drawing omits the callout, check that the original Hole feature still cuts the bore."]),
        .init("fastener", "Seat a socket head fastener", "Part design", "Check head clearance with a separate screw blank.", "190-marfik-lift.webp", 190, "bolt screw socket head fastener blank cap counterbore seating", [
                "Pick a circular rim on a flat seat. Choose Model → Socket Head Fastener Blank and verify the Seat Rim.", "Choose Fastener Size and Length Below Head. Preview the shank inside the bore.", "In Marfik, open Model → Parameters and change lift to 12 mm. One head rises above the clamp."
              ], ["If the blank appears on the XY plane, check the seat selection. The shank is smooth for fit checks."]),
        .init("thread", "Model a screw thread", "Part design", "Cut an internal or external thread from a cylindrical wall.", "10-metric-thread-pair.png", 10, "thread tap threads screw external internal pitch metric unc unf", [
                "Choose Model → Thread. Select the cylindrical wall and the rim where the thread starts.", "For M10 × 1.5, use a 10 mm shaft or an 8.5 mm pilot bore. Choose Hand and Threaded Length.", "Preview the runout at the far end and apply. Use STEP to exchange the modeled surfaces."
              ], ["Match an internal thread to its tap drill diameter. Reduce the length to leave room for entry relief."]),
        .init("round", "Fillet or chamfer an edge", "Part design", "Round an edge with a radius or cut a straight bevel.", "04-rounded-aluminum-enclosure.png", 4, "fillet radius round edges smooth corners bevel chamfer tangent", [
                "Choose Fillet for a round or Chamfer for a bevel. Start with one edge.", "Enter a small radius or distance and preview. Check the corner where the blend ends.", "Include tangent edges if you need a continuous transition. Increase the size gradually."
              ], ["If the blend fails, reduce the radius below the nearby wall thickness and test one edge at a time."]),
        .init("revolve", "Revolve a shaft", "Part design", "Turn a cross section around an axis to form concentric shoulders.", "201-monarch-stepped-shaft.webp", 201, "revolve lathe turn spin shaft radial axis", [
                "Sketch a closed half profile on one side of the rotation axis. Finish the sketch.", "Choose Revolve and select the axis. Set the angle to 360° for a full turn.", "Preview from the end. Verify the bore and shoulder diameters before applying."
              ], ["Keep the profile on one side of the axis to avoid overlapping material during rotation."]),
        .init("sweep", "Sweep a tube along a path", "Part design", "Carry a profile around bends in a route, with an optional twist.", "253-lira.webp", 253, "sweep path pipe tubing duct elbow wire twist routing along curve", [
                "Start with a finished profile and a separate path. Choose Sweep and identify the profile and route.", "In Lira, edit Twist vane in History. Set Twist to 60°.", "Preview the gold vane. The tip should stay at 65% of the root size as its orientation changes."
              ], ["If the inner bend folds into itself, soften the bend or reduce the profile size."]),
        .init("loft", "Loft between sections", "Part design", "Transition from one cross section to another, such as a rectangular duct with a narrower outlet.", "08-split-transition-duct.png", 8, "loft blend transition duct guide rail sections", [
                "Create closed profiles on distinct planes. Finish the sketches and choose Loft.", "Add sections in travel order and preview. Follow a corner from inlet to outlet.", "Check intermediate sections for twists before applying."
              ], ["If the transition crosses itself, inspect the section order and align corresponding corners."]),
        .init("screw", "Match a lead screw and nut", "Part design", "Fit a translating nut to a helical drive.", "18-meridian-raised.webp", 18, "lead screw leadscrew matching nut pitch spindle lift", [
                "Use Lead Screw to set the shaft diameter, length, pitch and hand. Preview and apply the shaft.", "Choose Matching Nut and select the screw. Preview the engagement at the starting position.", "In Meridian, inspect the assembly motion to see the carriage travel as the screw turns."
              ], ["If the nut leaves the thread, shorten the travel or move the starting position into the working length."]),
        .init("coil", "Wind a helical coil", "Part design", "Control the turn spacing and direction of a spring or winding.", "150-arcturus.webp", 150, "helical coil spring helix winding wire turns", [
                "Find Helical Coil in command search. Set the winding diameter and wire size.", "Adjust pitch, turns and hand. Preview from the side and check the gap between turns.", "Orbit to inspect the ends and apply."
              ], ["If adjacent turns touch, increase pitch or reduce the wire size."]),
        .init("gear", "Design a spoked gear", "Part design", "Change the web without changing the tooth pattern or the bore.", "213-denebola-spoked-drive.webp", 213, "gear teeth cog wheel spur helical hub keyway pinion spokes", [
                "In Denebola, choose Model → Bodies → Center wheel and click Edit Gear. For a new gear, search for Spur Gear.", "Under Web, replace the Spokes expression arms with 8. Wait for Preview ready.", "Compare Current and Proposed. Look for two extra spokes and an unchanged keyway."
              ], ["If spokes overlap, reduce their width or count. Keep the hub inside the inner web radius.", "For a mating rack, match the gear’s module and pressure angle."]),
        .init("rack", "Match a gear rack and pinion", "Part design", "Turn rotation into linear travel with matching teeth.", "183-kochab.webp", 183, "rack gear pinion herringbone linear travel module", [
                "Find Gear Rack in command search. Set the module and pressure angle to match the pinion.", "Place the pinion center one pitch radius above the pitch line. Align a tooth with a gap.", "In Kochab, recall Chevron. In Model → Parameters change helix from 24 deg to 0 deg and preview all three sets of straight teeth."
              ], ["Check the tooth count at the rack center. Even counts center a gap and odd counts center a tooth."]),
        .init("sheet", "Unfold sheet metal", "Part design", "Inspect a tray blank and export its bend lines for fabrication.", "221-grus-flat.webp", 221, "sheet metal bend folded flat blank unfold flange relief dxf", [
                "Edit Grus • Folded chassis in History. Switch from Folded to Flat.", "Open Blank Layout and check the four bend lines and corner reliefs.", "Choose Export Flat DXF → Outline and Bend Lines. Inspect CUT and BEND_UP separately."
              ], ["If bends overlap at a corner, shorten the flange or increase the relief before exporting."]),
        .init("draft", "Draft the walls of a housing", "Part design", "Taper the sides while holding the base fixed.", "12-drafted-housing.webp", 12, "draft faces taper slope angle neutral wall", [
                "Select the body and choose Model → Draft Faces. Pick the planar neutral face that stays fixed.", "Use Pick Walls or Select All Walls. Enter a signed draft angle.", "Preview from the side and reverse the angle if the opening narrows in the wrong direction."
              ], ["Include walls that meet the neutral face. Try a smaller angle to avoid collapsing a corner."]),
        .init("portofino", "Compare curves in Shape Study", "Part design", "Rank five foredeck shapes while holding the edge of the panel still.", "278-portofino.png", 278, "fairness optimize curvature mass beam control poles dimensions portofino", [
                "Open Portofino and choose Model → Shape Study. Select Foredeck crown and move along Z.", "Choose Curvature variation, five variants and 4 mm travel. Click Find shapes, then compare the first two results in XZ.", "Apply a shape. In Parameters, change beam to 580 mm. The deck widens and keeps the new profile."
              ], ["Use an independent NURBS wall with at least three rows and columns. Check the locked poles and limits if all trials are rejected."]),
        .init("seabird", "Match two surface sheets", "Part design", "Share position, tangent or curvature across a NURBS seam.", "279-seabird.png", 279, "seabird sew trim untrim coons boundary G0 G1 G2 through points continuity", [
                "In Seabird, edit West sail. Raise column 4, row 2 from 79 to 82 mm in Z. Preview, then apply.", "Edit East sail. Inspect column 1, row 2 and the two rows of neighboring controls. The G2 match keeps the panels aligned.", "Use Zebra to follow a reflection across the join."
              ], ["Choose compatible untrimmed rims. Detach the match before changing the shared control points independently."]),
        .init("levante", "Sculpt and twist a blade", "Part design", "Shape a subdivision solid and adjust a deformation in its history.", "280-levante.png", 280, "levante subdivide crease cage loop mirror stretch taper lattice path bend bulge", [
                "In Levante, edit Starboard blade. Find Twist and change 34° to 12°.", "Choose Check solid, then Apply. Recall Pitch to compare both tips.", "To start your own part, choose Model → Sculpt. Pick an edge and use Insert loop to add controls."
              ], ["If the surface folds, reduce the movement or add a control loop near the affected area."]),
        .init("brezza", "Reverse engineer an STL scan", "Part design", "Fit a surface to a mesh and measure the difference.", "281-brezza.png", 281, "brezza reverse engineering reconstruction deviation inspect scan patch cylinder sphere cone", [
                "In Brezza, edit Surface. Increase Depth from 3 to 5 mm. Inspect the back of the panel.", "For a new scan, choose File → Inspect STL Reference. Confirm units and choose Inspect.", "Choose Reverse Engineer, then Patch. Select the direction facing the skin and choose Analyze. Review the deviations before creating the surface."
              ], ["Use a view without undercuts. For primitive recognition, isolate one feature with the selection box."]),
        .init("freeform", "Reshape a freeform wing", "Part design", "Move both tips of a racing wing while the center stays fixed.", "269-freeform.png", 269, "surface freeform curvature wing panel sculpt control points", [
                "In Imola, edit the first Surface in History. Open Freeform → Plan.", "Change Sweep from 32 to 22 mm. Preview the leading trim and both tips.", "Apply. Each tip moves 10 mm along the chord. Inspect the reflections in Photo Studio with Zebra Stripes."
              ], ["If the surface folds, reduce the displacement and check the control grid from another angle."]),
        .init("combine", "Combine or split solids", "Part design", "Cut one body with another, join two solids or divide a body at a plane.", "08-split-transition-duct.png", 8, "boolean union join intersect subtract split cut body keep side", [
                "For Boolean, select the body to change first and the tool body second. Choose which material to keep.", "For Split Body, choose a plane through the solid, then choose one side or both.", "Orbit the preview to check the boundary and confirm the resulting body count."
              ], ["Check for real overlap. A plane that only touches an outer face cannot split the body."]),
        .init("pattern", "Repeat a body or feature", "Part design", "Space copies in a row, around a center, at sketch points or along a curve.", "01-copy-four.webp", 1, "body pattern repeat feature array copies duplicate path sketch point mirror", [
                "Choose Body Pattern for complete solids or Repeat Feature to repeat a machining operation.", "For a regular pattern enter count and spacing. For Path Pattern choose a curve. Use Mirror Body for a reflected copy.", "Preview the farthest copy and check that it lands where intended."
              ], ["Reduce the count to two and verify spacing and direction before increasing it again."]),
        .init("transform", "Move, rotate or scale a body", "Part design", "Adjust a body’s placement or change its size.", "workspace-monarch.png", 209, "transform translate move rotate solid scale resize position alignment", [
                "In Bodies, choose the solid and open Move / Rotate. Use the handles or enter a translation or angle.", "To change the size instead, use Scale Body and check the center of scaling.", "Preview from two directions and verify that mating faces still line up."
              ], ["If neighboring parts should move too, cancel and select the whole component or group."]),
        .init("parameters", "Link dimensions with a parameter", "Part design", "Change several features together with one named value.", "kraz-linked-dimensions.png", 163, "parameter formula variables expression equation linked dimensions", [
                "Open Model → Parameters. In Almach change crown to 80 mm and preview the windings around the cylinder.", "Apply, then try 108 mm. Watch both windings flare outward.", "In a new part, create a length called stock_width. Use stock_width / 6 in a depth field."
              ], ["Check units and dependencies. A length field needs a length result and a formula cannot depend on itself."], shortcuts: ["⌘Z   Undo an applied change"]),
        .init("repair", "Repair a broken reference", "Part design", "Find the first feature that stopped rebuilding after a change.", "janus-repair.png", nil, "invalid failed broken lost reference missing face edge repair history error cannot preview disabled apply", [
                "Start with the earliest problem in History. Inspect the face, edge or profile it expected.", "Edit the feature and replace the missing selection with geometry from an earlier step.", "Preview again and review the dependent changes before applying."
              ], ["If an upstream edit removed the reference entirely, undo that edit and inspect its dependencies first."], shortcuts: ["⌘Z   Undo"]),
        .init("assembly", "Reuse parts in an assembly", "Assemblies", "Keep repeated components connected to their source.", "maccad-imperial.gif", 245, "linked instance assembly insert component placement import refresh link", [
                "Use Linked Instance for another placement of a body in this design. For an external source, use a linked assembly.", "In Imperial, open Model → Linked Assemblies. Choose Cartridge 1 and inspect its source.", "After a source change, choose Preview Refresh and review every affected occurrence before applying."
              ], ["Keep source documents available. Refresh nested links from the innermost component outward."]),
        .init("fitted", "Build a fitted part", "Assemblies", "Size a new bracket, sleeve or case from an existing solid.", "239-pyxis-enclosure.webp", nil, "adapter fitted part fit case enclosure sleeve bracket", [
                "Select the source body, choose Model → Build Fitted Part and pick the shape.", "Enter Clearance and Wall thickness. Choose Preview and Fit Source and Part.", "Use Follow Source Position to keep the part with its source as the assembly moves."
              ], ["Inspect the source’s local axes. The fit uses the rectangular bounds in those coordinates."]),
        .init("joint", "Give a crank one rotation", "Assemblies", "Mate two circular rims and inspect the remaining degrees of freedom.", "saros-smart-joint.png", 215, "assembly motion joint concentric hinge slider mate solver align bearing shaft degrees freedom constraint", [
                "In Saros Crank, recall Crank travel. Choose Model → Assembly Motion and select Crank swing.", "Expand Suggested joints. Follow the two highlighted 9 mm rims at the offset bore.", "Set Angle to 90° and preview. Check the remaining movement and the grip’s position."
              ], ["If the joint conflicts, check which part is fixed and whether another mate already locks this axis."]),
        .init("motion", "Play a drive and export a movie", "Assemblies", "Watch the mechanism run, inspect a pose and save the cycle as an MP4.", "218-aurelia.gif", 218, "motor drive playback animation movie video mp4 run play move gears movement animate export", [
                "Choose Motion → Play Drive. Pause while the gears are turning.", "Scrub through one cycle. Check how the hands move relative to each other.", "Frame the machine and choose Motion → Export Animation. Review the duration and save the movie."
              ], ["If playback is unavailable, finish the active edit and check that this design has a saved drive."]),
        .init("simulation", "Diagnose a stalled drive", "Assemblies", "Compare required torque against the available motor torque.", "247-simulation.png", 247, "simulation simulate motor load stall torque graph trail", [
                "In Regent, play the drive and choose Edit Drive → Simulate. Set playback to 0.25×.", "Drag across the graph to scrub. Under Motor load and requirements lower Available torque from 1.5 to 0.4 N·m.", "Find the 0.42 N·m requirement and restore 1.5 N·m."
              ], ["If timing still fails, compare the index duration with the maximum index window."]),
        .init("suspension", "Check bump steer", "Assemblies", "Compare toe as the front wheels rise and fall.", "270-study.png", 270, "ascari steering suspension study toe bump steer", [
                "In Ascari, recall Parabolica. Return to Model and choose Model → Suspension Study.", "Press Cycle, then pause and reset. Under Travel, set Rack to 0 mm.", "Drag the toe graph to +25 mm. Compare the two wheels with the rack held still."
              ], ["Reset before comparing runs so the starting wheel and rack positions agree."]),
        .init("leonardo", "Drive Leonardo’s wings", "Assemblies", "Follow the pedal shaft through the miter gears and see the outer wings turn as they rise.", "276-leonardo.png", 276, "leonardo ornithopter da vinci linkage study inverse dynamics wing span crank reaction hinge dead center cam lift pitch treadle pedal tiller rudder", [
                "Open Leonardo, recall Stroke and choose Run Linkage. Watch the wing tips through three pedal turns.", "Choose Pause, then Results. Compare the outer wings at 90° and 270°. The cams hold on the downstroke and turn the wings by 25° on the way up.", "Choose Done, then Edit Study… to inspect the cam profiles. Set wing lifts #18 and #19 to 0° and choose Preview to compare a stroke with no pitch change. Choose Done to discard the preview.", "In Parameters, preview wing_span at 1,440 mm instead of 1,360 mm. Recall Planform after applying the edit."
              ], ["If the sweep stops at dead center, shorten the sweep or start from a different pose. Use one independent driven hinge per freedom."]),
        .init("nautilus", "Steer a working thruster", "Assemblies", "Turn the pod while the propeller spins and change the pitch of all five blades.", "275-nautilus.png", 275, "nautilus thruster compound motion steer rotate trunnion propeller throttle pitch", [
                "Open Nautilus and choose Run Compound Motion. Set Speed to 6 rpm.", "Set Steer to 90° and Pitch to −45°. Pause, then drag Drive to look inside the pod.", "Choose Done and recall Sun gear in Photo Studio to lift the gearbox deck."
              ], ["Use Model → Compound Motion to reopen the controls. Finish other edits first."]),
        .init("transmission", "Trace a drive under load", "Assemblies", "Follow a 1,200 rpm input through two spiral bevel pairs and a planetary reduction.", "275-planetary.png", 275, "drive engineering gear bevel worm differential torque backlash preload bearing shaft deflection optimize", [
                "In Nautilus, choose Model → Drive Engineering. The independent preset predicts 125 rpm at the propeller.", "In Shaft, increase Pair preload from 250 N to 1,000 N. The lighter bearing retains about 262 N.", "In Search, select Mass and choose Compare Options. Review the estimated life and deflection before choosing a shaft."
              ], ["Use Model → Right-Angle Drive in an empty part to preview a new gear pair."]),
        .init("precision", "Inspect a bore and check tool access", "Inspection", "Check a measured offset and explore tilted approaches on a twisted blade.", "275-propeller.png", 275, "precision GD&T datum runout inspection machining cutter tool access tilt holder", [
                "In Nautilus, choose Model → Precision Inspection and select Hub race 3 and a Ø70 rim.", "Compare measurements with near offsets of 0.036 and 0.048 mm. The diametrical position error is 0.12 mm.", "Switch to cutter access and select Blade 1 · swept foil. Try a 28° tilt limit."
              ], ["The access estimate covers one body. Check the toolpath, stock, neighbors and fixtures separately."]),
        .init("structural", "Inspect a loaded wing spar", "Inspection", "Compare displacement under different load directions.", "273-displacement.png", 273, "maranello formula f1 car structural study stress strain displacement finite element analysis deflection optimize load", [
                "In Maranello, recall Officina. Return to Model and choose Model → Structural Study.", "Filter for spar and select DRS spar. Choose Aluminum and axis X. Set the fixed end to Min.", "Solve with 24 grid divisions. Compare the free end under a downward load and a sideways load."
              ], ["Check the load units and the fixed end before comparing studies. Treat the result as an estimate."]),
        .init("measure", "Measure and check fit", "Inspection", "Inspect selected geometry or find the center of mass of the visible assembly.", "planetary-mass.png", 229, "measure dimensions distance angle clearance gap fit interference collision mass properties weight volume density checks", [
                "Use Measure to pick the geometry for distance or angle. Choose the matching pick type before selecting.", "For weight and balance choose Measure → Mass Properties. Pick one body or set Scope to Visible.", "Choose Saved density to use each body’s assigned value. Compare the centroid after isolating a component."
              ], ["If the total seems low, exit isolation and check visibility and saved densities."]),
        .init("printing", "Will it print?", "Files & automation", "See whether a part fits your printer and inspect the build orientation.", "303-orbita.png", 303, "printer 3mf print studio fdm plate maker fit supports filament calibration print reliability printer fingerprint virtual prints", [
                "Choose File → Print Studio. Set printer, nozzle and material. Choose the ring, sun and three planets in Orbita. Turn on Print in place so they stay meshed.",
                "Choose As modeled (+Z). Read the warnings, drag to orbit and double-click a part to see its options. Inspect highlights downward surfaces.",
                "Save the reviewed plate. For the carrier alone, turn Print in place off and choose Upside down. Confirm supports, placement and gap in the slicer."
              ], ["Use Print Reliability to compare six directions and record readings under Printer fingerprint. Practice keeps synthetic readings separate. Enter measured clearances in Printer & material. For a part too large for the bed, choose Make It Fit & Maker Tools."]),
        .init("checks", "Run manufacturing checks", "Inspection", "Find potential issues with a print, machined part or laser cut.", "01-first-plate.png", 1, "manufacturing checks design cnc machining laser fdm 3d print overhang", [
                "Choose Model → Manufacturing Checks. Select FDM, CNC or Laser and choose thresholds for your equipment.", "Choose Check. Select a finding and press Fit Finding to see the affected geometry.", "If Preview Correction is available, compare the proposed change with the current part before applying."
              ], ["For a hole reported by CNC, compare the bore diameter with the tool and check the drill reach separately."]),
        .init("section", "Look inside with Section and Blueprint", "Inspection", "Cut away part of a model visually and compare it with the intact machine.", "cyclone-blueprint-section.png", 17, "section cutaway cross section slice see inside blueprint xray view split screen", [
                "Choose Inspect → Section. In the inspector, choose a plane and slide the cut through the machine.", "Switch the retained side if the housing still obscures the internals.", "Turn on Blueprint in the toolbar. Drag the divider to compare the views. Choose Model to close both."
              ], ["If the machine disappears, move the cut back into the model bounds or switch the retained side."]),
        .init("drawing", "Make a dimensioned shop drawing", "Drawings", "Show a bore in section and export the sheet to PDF.", "workspace-shop.png", 16, "shop drawing print dimensions part hole callouts title sheet pdf export", [
                "Select one body and choose Drawing → Shop Drawing, or press ⌘K and search for PDF.", "Open Section. Set XZ and Percentage at 50%. For hole callouts and center marks, open Dimensions.", "Choose Save Layout and save the part. Use Export PDF for the sheet or the adjacent menu for SVG or DXF."
              ], ["Automatic hole callouts require a verified Hole feature. Use explicit dimensions for a sketched opening."]),
        .init("assembly-drawing", "Draw an assembly", "Drawings", "Inspect overall dimensions and a section through multiple parts.", "cyclone-engineering.png", 17, "assembly drawing sheet parts list section balloons orthographic detail", [
                "Restore the assembled view. Make the required bodies visible and finish any active edit.", "Choose Drawing → Assembly Drawing. Check overall dimensions on the first sheet.", "Set Section A–A to XZ and press Center. Follow the hatching between adjacent parts."
              ], ["For a missing part check visibility, isolation and the section position."]),
        .init("exploded", "Separate an assembly for presentation", "Drawings", "Pull groups apart in a saved exploded layout.", "cyclone-exploded.png", 17, "exploded view explode disassemble parts layout presentation engineering", [
                "In Cyclone, choose View → Show Exploded View and open Edit Exploded Layout.", "Adjust one group’s direction and distance, then save the layout and the document.", "Choose Drawing → Exploded Assembly Drawing and compare Presentation with Engineering."
              ], ["If a body stays behind, check its group assignment. A zero travel distance leaves a group stationary."]),
        .init("appearance", "Change a body’s finish", "Presentation", "Give individual solids different metals, plastics or colors.", "168-kitalpha-blue.webp", 168, "appearance color paint material metal plastic steel aluminum brass finish texture", [
                "In Kitalpha, recall Emerald dial. Return to Model and select Chapter ring.", "In the inspector, choose Appearance → Anodized Blue. Recall Emerald dial again.", "Inspect the blue ring and the untouched green bridge inlays. Choose Default to restore the original color."
              ], ["If the wrong part changed, undo and select the individual solid under Bodies."]),
        .init("studio", "Light a part in Photo Studio", "Presentation", "Use reflections to reveal turned metal and frame a finished image.", "217-capella-cinema.webp", 217, "photo studio cinema render lighting reflections material finish appearance image png camera save picture", [
                "In Capella, recall Capella • North light. Choose Preset → Cinema in Photo Studio.", "Rotate the lighting until the long highlight describes the curved surface. Use Fill HD Frame and check the shadow margins.", "Use Saved Views in the toolbar or Views menu to save the lighting and camera. Choose Export Studio PNG."
              ], ["If materials disappear while inspecting, set Surface to Normal to leave Zebra Stripes or Draft Analysis."]),
        .init("exchange", "Save, import and export a part", "Files & automation", "Keep an editable original and choose an exchange format for the next step.", "16-spindle-cartridge.webp", 16, "save as export step stl 3mf mesh 3d print import open file package", [
                "Save the .maccad package first. Keep its contents together when moving the file.", "In File → Save or Export, use STEP for solids, STL for a mesh or 3MF for named print objects. Check the body scope.", "Open STEP starts a new design. Import STEP adds solids to the current one."
              ], ["If an example appears as a folder, select the enclosing .maccad package in File → Open."], shortcuts: ["⌘S   Save", "⌘O   Open"]),
        .init("macpoly", "Shape the Argento II grip in MacPoly", "Files & automation", "Try a new grip and finish without moving the camera controls.", "live-link-review.png", 358, "macpoly live link camera grip palm rest cadlink cadreturn", [
                "Open a copy of Argento II. In File → MacPoly Live Link…, select Palm rest, include saved motion and click Create Link.",
                "In MacPoly, open the link from File → MacCad Live Link…. Raise Palm rest by 1.5 mm, apply the sculpt and choose Save Return for Review.",
                "Back in MacCad, choose Review Return. Compare Current and Proposed, check the fit error and click Apply Changes. Undo restores the original grip."
              ], ["MacPoly is a separate app. If the camera changed, refresh the link in MacPoly and save a new return."]),
        .init("mcp", "Connect an AI client with MCP", "Files & automation", "Ask your client to inspect a copy of a design before requesting an edit.", "16-spindle-cartridge.webp", 16, "mcp ai automate automation model context protocol server assistant headless agents live preview", [
                "In MacCad → Settings → Agents, choose Live Preview to watch, Review to approve changes, Interactive to edit together or Headless to work offscreen.",
                "Follow the setup steps for your client, reconnect and use Copy Test Prompt. In a visible window the MCP badge shows the client’s reported name.", "Give the client a copy of the spindle cartridge. Ask it to preview changing the bolt circle from 88 to 90 mm and compare the fit before saving."
              ], ["Check the executable location and client permissions. Only give the client access to designs you intend to share."])
    ]

    static func article(_ id: String) -> LearningHelpArticle? { articles.first { $0.id == id } }

    static func topic(for kind: ModelCommand.Kind) -> String {
        switch kind {
        case .extrude, .cut: "extrude"; case .hole: "hole"; case .fastenerBlank: "fastener"
        case .thread: "thread"; case .revolve: "revolve"; case .boolean, .bodySplit: "combine"
        case .fillet, .chamfer: "round"; case .transform, .bodyScale: "transform"
        case .bodyPattern, .pathPattern, .pointPattern, .bodyMirror, .repeatFeature: "pattern"
        case .bodyInstance: "assembly"; case .fittedPart: "fitted"; case .shell: "shell"
        case .draft: "draft"; case .loft: "loft"; case .sweep: "sweep"
        case .leadScrew, .matchingNut: "screw"; case .spurGear: "gear"; case .gearRack: "rack"
        case .helicalCoil: "coil"; case .sheetMetal: "sheet"
        }
    }

    @MainActor static func context(_ document: SceneDocument?) -> LearningHelpArticle {
        guard let d = document else { return articles[0] }
        let id: String = if let command = d.command { topic(for: command.kind) }
        else if d.faceStart != nil { "pick-face" }
        else if d.spatialEditor != nil { "spatial" }
        else if d.shapeStudyOpen { "portofino" }
        else if d.sculptEditor != nil { "levante" }
        else if d.meshInspection != nil { "brezza" }
        else if let panel = d.surfaceEditor { panel.design.depth == 0 ? "seabird" : "freeform" }
        else if d.sketchRelation != nil { "constraints" }
        else if d.sketch != nil { "sketch" }
        else if d.faceRepair != nil { "repair" }
        else if d.inlineSolidDimensionDraft != nil || d.localFaceEditor != nil { "direct" }
        else if d.isEditingParameters { "parameters" }
        else if d.nativeInsertion != nil || d.componentPlacementDraft != nil { "assembly" }
        else if d.linkageState != nil || d.linkageOpen { "leonardo" }
        else if d.compoundState != nil { "nautilus" }
        else if d.suspensionOpen { "suspension" }
        else if d.simulationDrive != nil { "simulation" }
        else if d.motorEditorID != nil || d.playbackDrive != nil || d.handCrank != nil { "motion" }
        else if d.assemblyMotionEditorID != nil || d.jointPlayback != nil || d.mechanismOpen { "joint" }
        else if d.measurementMode != nil { "measure" }
        else if d.printStudioOpen { "printing" }
        else if d.manufacturingChecksEditorID != nil { "checks" }
        else if d.explodedEditorID != nil { "exploded" }
        else if d.showsStudio { "studio" }
        else if d.viewportSection != nil || d.blueprintSplit != nil { "section" }
        else if d.isShowingExplodedView { "exploded" }
        else if d.commandSearch { "shortcuts" }
        else if d.error != nil { "repair" }
        else { "workspace" }
        return article(id) ?? articles[0]
    }

    private static let stopWords: Set<String> = [
        "a", "an", "and", "can", "do", "for", "from", "how", "i", "in", "is", "it", "make", "my", "of",
        "on", "or", "the", "to", "what", "where", "with", "please", "using", "use"
    ]

    private static func tokens(_ text: String) -> Set<String> {
        let words = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map { word -> String in
                switch word {
                case "bodies": "body"
                case "edges", "faces", "holes", "gears", "solids", "corners", "walls", "dimensions": String(word.dropLast())
                default: String(word)
                }
            }
        return Set(words).subtracting(stopWords)
    }

    /// A missing pick needs instructions for making the selection. Geometry failures
    /// instead benefit from troubleshooting advice for the current operation.
    static func suggestion(_ article: LearningHelpArticle, for message: String) -> String? {
        let words = tokens(message)
        let picking = !words.isDisjoint(with: ["select", "choose", "pick"])
        let candidates = picking ? article.steps : article.recovery
        let subject = words.subtracting(["select", "choose", "pick", "one", "least", "at"])
        return candidates.max { tokens($0).intersection(subject).count < tokens($1).intersection(subject).count }
    }

    // Index once so each keystroke only compares short, folded tokens.
    private static let index = articles.map { article in
        (title: tokens(article.title + " " + article.id), aliases: tokens(article.keywords),
         body: tokens(([article.summary, article.category] + article.steps + article.recovery + article.shortcuts).joined(separator: " ")))
    }

    static func search(_ query: String) -> [LearningHelpArticle] {
        let words = tokens(query)
        if words.isEmpty { return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? articles : [] }
        let exactTool = ModelCommand.Kind.allCases.first {
            $0.rawValue.caseInsensitiveCompare(query.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }.map(topic(for:))
        var matches: [(Int, Int)] = []
        for (position, entry) in index.enumerated() {
            if articles[position].id == exactTool {
                matches.append((position, Int.max))
                continue
            }
            var score = 0
            for word in words {
                if entry.title.contains(word) { score += 10 }
                else if entry.aliases.contains(word) { score += 7 }
                else if word.count > 2 && (entry.title.contains { $0.hasPrefix(word) } || entry.aliases.contains { $0.hasPrefix(word) }) { score += 4 }
                else if entry.body.contains(word) { score += 1 }
                else { score = 0; break }
            }
            if score > 0 { matches.append((position, score)) }
        }
        return matches.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.map { articles[$0.0] }
    }
}
