"""SCR-01–04. Run via python3 Scripts/with-maccad-scratch.py python3 -I -S -B Tests/MacCadHarness/test-script-api.py."""
import json
from pathlib import Path
import subprocess
import sys
import unittest

SCRIPTS = Path(__file__).resolve().parents[2] / "Scripts"
sys.path.insert(0, str(SCRIPTS))
import maccad as cad

NS = "76A4C881-3005-4D8D-84E4-8143EE6BE5A1"
PLATE = """from maccad import *
title("Fixture")
group("Base", 12, Z)
width = parameter("width", 100, 90, 160, 5)
metal = choice("metal", ["turnedBrass", "turnedSteel"], 0)
plate = Box(width, 90, 12, radius=5, material=metal)
plate.holes(BoltCircle(6,60), 6, counterbore=(11,4))
show(plate)
"""


class ScriptAPI(unittest.TestCase):
    def evaluate(self, source, **kwargs):
        result = cad.run(source, namespace=NS, **kwargs)
        self.assertNotIn("error", result, result.get("error"))
        return result

    def test_stable_ids_on_regeneration_and_consumed_tools(self):
        original = self.evaluate(PLATE)
        result = self.evaluate(PLATE, values={"width": 130.0, "metal": 1.0})
        part = result["manifest"]
        self.assertEqual(part["bodies"][0]["appearance"], "turnedSteel")
        self.assertEqual(part["features"][1]["parameters"]["loft"]["_0"]["width"], 130)
        self.assertEqual(original["lines"], result["lines"])
        self.assertEqual(len(result["lines"]), 28)
        self.assertEqual(len(part["bodies"]), 13)
        cuts = [f for f in part["features"] if f["type"] == "boolean"]
        self.assertEqual([len(f["inputs"]) for f in cuts], [7, 7])
        self.assertEqual(cuts[1]["inputs"][0]["featureId"], cuts[0]["id"])
        self.assertEqual(part["explodedView"]["groups"][0]["bodyIds"], [part["bodies"][0]["id"]])
        self.assertNotEqual(cad.run(PLATE)["manifest"]["documentId"], part["documentId"])

    def test_breakpoint_before_statement_and_inside_function(self):
        partial = self.evaluate(PLATE, stopLine=7)
        self.assertEqual(len(partial["manifest"]["features"]), 2)
        self.assertEqual(set(partial["lines"].values()), {6})
        source = "def bar():\n    # blank\n    Box(4,5,6)\nbar()"
        stopped = self.evaluate(source, stopLine=2)
        self.assertEqual(stopped["stoppedLine"], 3)
        self.assertEqual(stopped["manifest"]["bodies"], [])
        self.assertEqual(set(self.evaluate(source)["lines"].values()), {3})

    def test_feature_defaults_and_local_geometry(self):
        source = """@feature("Drive")
def wheel(teeth=32, bore=8):
    return Gear(teeth, 1, 16, bore=bore, center=(0,-211,5), axis=Y)
show(wheel())
"""
        result = self.evaluate(source, values={"teeth": 24})
        self.assertEqual(result["title"], "Drive")
        self.assertEqual([c["name"] for c in result["controls"]], ["teeth","bore"])
        gear,mount = result["manifest"]["features"]
        self.assertEqual(gear["parameters"]["teeth"], 24)
        self.assertLessEqual(gear["parameters"]["toothThinning"], .25)
        self.assertEqual(tuple(mount["parameters"]["translation"]), (0,-219,5))

    def test_interpreter_matches_import(self):
        cad.reset(NS)
        main = cad.Cylinder(30, 10, bore=10)
        main.material = cad.Aluminum.brushed
        main.join(cad.Cylinder(12, 5, center=(0,0,5)))
        expected = cad.show(main)
        source = """from maccad import *
main = Cylinder(30, 10, bore=10)
main.material = Aluminum.brushed
main.join(Cylinder(12, 5, center=(0,0,5)))
show(main)
"""
        self.assertEqual(expected, self.evaluate(source)["manifest"])

    def test_printed_drive_profiles(self):
        # MOD-173. Preserve the screw as a referenced parent until the nut exists.
        source = """from maccad import *
ring = Gear(54, 2, 12, rim=10, thinning=.48, center=(0,0,6))
screw = LeadScrew(12, 3, 24, center=(0,0,12))
nut = MatchingNut(screw, 15, .25)
nut.move((-18, 0, 6))
"""
        ring, screw, nut, move = self.evaluate(source)["manifest"]["features"]
        self.assertEqual(ring["parameters"]["rimThickness"], 10)
        self.assertEqual(ring["parameters"]["toothThinning"], .48)
        self.assertEqual(nut["parameters"], {"length":15,"radialClearance":.25})
        self.assertEqual(nut["inputs"][0]["featureId"], screw["id"])
        self.assertEqual(move["inputs"][0]["featureId"], nut["id"])
        for bad in ("Gear(33,2,10,rim=4)", "Gear(54,2,10,bore=3,rim=4)",
                    "Gear(18,2,10,thinning=.51)", "MatchingNut(ring,15,.2)",
                    "MatchingNut(screw,15,.35)", "MatchingNut(screw.move((1,0,0)),15,.2)"):
            self.assertIn("error",cad.run(source+bad))

    def test_patterns_commands_and_macro_edits(self):
        source = """for i, pair in enumerate(Grid(2,2,20,10)):
    x, y = pair
    if i % 2 == 0:
        command("create_sketch", {"center":[x,y], "width":10, "closed":True}, alias=f"pad{i}")
print("Count", 2)
"""
        result = self.evaluate(source)
        self.assertEqual(result["log"], ["Count 2"])
        self.assertEqual(result["steps"][-1], {"command":"create_sketch", "as":"pad2",
                         "arguments":{"center":[-10,5], "width":10, "closed":True}})
        edits = self.evaluate("model_edit('pitch', 5)\nfinish_body('Hub', 'turnedSteel')")
        self.assertEqual(edits["edits"], [{"parameter":"pitch","value":5}, {"body":"Hub","finish":"turnedSteel"}])

    def test_diagnostics_and_limits(self):
        for body in ("import math", "open('x')", "run('')", "Box.__name__", "a = (", "1 / 0",
                     "range(2500)", "'a' * 100", "2 ** 500", "while True: pass", "1e999",
                     "Box(1,2,3,radius=5)", "Gear(32,1,8,bore=40)", "choice('a',['b','b'])",
                     "command('x', {'v':Box(1,1,1)})"):
            with self.subTest(body=body):
                result = cad.run("title('Example')\n" + body)
                self.assertEqual(set(result), {"error","line"})
                self.assertEqual(result["line"], 2)
        self.assertIn("error", cad.run(PLATE, values={"metal": .5}))
        self.assertIn("error", cad.run("def again(): return again()\nagain()"))
        self.assertIn("budget", cad.run("for i in range(2048):\n    for j in range(2048): pass")["error"])

    def test_mixed_operations_are_never_silently_dropped(self):
        modes = ("Box(10,20,4)", "model_edit('pitch',3)", "command('create_sketch',{})")
        for first in modes:
            for second in modes:
                if first != second:
                    result = cad.run(first + "\n" + second)
                    self.assertEqual(result["line"], 2)
                    self.assertIn("separate scripts", result["error"])

    def test_control_registry_and_shared_data_limits(self):
        source = "for i in range(128): parameter(f'p{i}',5,0,10)"
        result = self.evaluate(source, values={f"p{i}":7 for i in range(128)})
        self.assertEqual([c["value"] for c in result["controls"]], [7]*128)
        self.assertIn("128", cad.run(source.replace("128","129"))["error"])
        for nested in ("v = [v,v,v,v]", "v = v+v"):
            source = "v = 'abc'\nfor i in range(14): " + nested + "\ncommand('create_sketch',{'v':v})"
            self.assertIn("error", cad.run(source))

    def test_isolated_worker_protocol(self):
        request = dict(source=PLATE, values={"width":130}, namespace=NS)
        output = subprocess.run([sys.executable, "-I", "-S", "-B", str(SCRIPTS/"maccad.py")],
                                input=json.dumps(request), text=True, capture_output=True, check=True, timeout=10)
        self.assertEqual(json.loads(output.stdout), json.loads(json.dumps(cad.run(**request))))


if __name__ == "__main__":
    unittest.main()
