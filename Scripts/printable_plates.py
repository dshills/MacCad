#!/usr/bin/env python3
"""Export one file per bed through Print Studio. Verify the actual, transformed 3MF vertices."""
import argparse
from collections import Counter
from itertools import combinations
import json
from math import isfinite
from pathlib import Path
from shutil import copyfile
from xml.etree import ElementTree
from zipfile import ZipFile

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, temp_client
from printable import NAMES, filename

# Each line uses a deliberate bed face. '*' includes all remaining active solids.
GEARS = ("Ring","Sun","Planet 1","Planet 2","Planet 3")
BEDS = {
    299: [("foot","upright",("Foot",)), ("cradle","right",("Cradle","Thumbwheel 2")),
          ("wheel","left",("Thumbwheel 1",))],
    300: [("tray","upright",("Organizer",)), ("cups","upright","*")],
    301: [("links","upright","*")],
    302: [("pot","upright",("Reliquary",)), ("leaves","upright","*")],
    303: [("carrier","inverted",("Carrier",)), ("gears","upright",GEARS)],
    304: [("plug","inverted",("Plug",)), ("lock","upright","*")],
    305: [("wheel","right",("Thrust wheel",)), ("bed","upright",("Bed",)), ("jaw","right","*")],
    306: [("arms","right",("Upright","Cantilever")), ("lamp","upright","*")],
    307: [("dial","upright",("Chapter disc",)), ("hands","upright","*")],
}


def check_plate(path, expected, assembled):
    """Check identities, manifold edges, coordinates, transforms, gaps and bed seating."""
    with ZipFile(path) as z:
        assert z.testzip() is None
        xml=ElementTree.fromstring(z.read("3D/3dmodel.model"))
    assert xml.get("unit")=="millimeter"
    objects={obj.get("id"):obj for obj in xml.findall("./{*}resources/{*}object")}
    items=xml.findall("./{*}build/{*}item")
    assert len(items)==len(objects)==len(expected)>0
    boxes={}
    transforms=set()
    triangles=0
    for item in items:
        obj=objects.pop(item.get("objectid"))
        name=obj.get("name")
        body=obj.get("partnumber").lower()
        assert expected[name].lower()==body and name not in boxes
        m=tuple(map(float,item.get("transform").split()))
        assert len(m)==12 and all(isfinite(x) for x in m)
        transforms.add(m)
        # Each plate uses quarter turns and translation. Reject mirroring.
        a,b,c,d,e,f,g,h,i=m[:9]
        assert a*(e*i-f*h)-b*(d*i-f*g)+c*(d*h-e*g)==1
        vertices=[]
        for vertex in obj.findall("./{*}mesh/{*}vertices/{*}vertex"):
            x,y,z=(float(vertex.get(k)) for k in "xyz")
            p=tuple(m[k]*x+m[k+3]*y+m[k+6]*z+m[k+9] for k in range(3))
            assert all(isfinite(t) for t in p)
            vertices.append(p)
        lo,hi=(tuple(op(axis) for axis in zip(*vertices)) for op in (min,max))
        assert min(lo[:2])>=4.9999 and max(hi[:2])<=175.0001 and abs(lo[2])<.0001 and 0<hi[2]<=180
        boxes[name]=(lo,hi)
        edges=Counter()
        for tri in obj.findall("./{*}mesh/{*}triangles/{*}triangle"):
            u,v,w=(int(tri.get(k)) for k in ("v1","v2","v3"))
            assert len({u,v,w})==3 and 0<=min(u,v,w) and max(u,v,w)<len(vertices)
            edges.update(((u,v),(v,w),(w,u)))
            triangles+=1
        assert edges and all(n==1 and edges[v,u]==1 for (u,v),n in edges.items())
    if assembled:
        assert len(transforms)==1 and set(boxes)==set(GEARS)
    else:
        for (lo,hi),(o,p) in combinations(boxes.values(),2):
            assert max(max(o[k]-hi[k],lo[k]-p[k]) for k in (0,1))>=2.9999
    return triangles


def jobs(number, names):
    remaining=dict(names)
    for stem,face,labels in BEDS[number]:
        labels=list(remaining) if labels=="*" else labels
        selected={k:remaining.pop(k) for k in labels}
        yield stem, face, selected, stem=="gears"
    assert not remaining,remaining


def audit(number, out):
    """Check a checked-in handoff without launching a MacCad test host."""
    model=json.loads((EXAMPLES/filename(number)/"manifest.json").read_text())
    consumed={item["bodyId"] for f in model["features"] if f["type"]=="boolean"
              for item in f["inputs"] if item["role"]=="tool"}
    names={b["name"]:b["id"] for b in model["bodies"] if b["id"] not in consumed}
    directory=out/str(number)
    remaining=set(directory.glob("*.3mf"))
    total=0
    for stem,face,selected,assembled in jobs(number,names):
        files=sorted(directory.glob(stem+"*.3mf"))
        assert files and (not assembled or len(files)==1)
        for path in files:
            remaining.remove(path)
            with ZipFile(path) as z:
                tree=ElementTree.fromstring(z.read("3D/3dmodel.model"))
            labels=[node.get("name") for node in tree.findall("./{*}resources/{*}object")]
            total+=check_plate(path,{name:selected.pop(name) for name in labels},assembled)
        assert not selected,selected
    assert not remaining,remaining
    print(number,len(names),"objects",total,"triangles",flush=True)


def make(s, number, folder, args):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:1]
    model=s.model()
    live={b["id"] for b in model["document"]["bodies"]}
    names={b["name"]:b["id"] for b in model["manifest"]["bodies"] if b["id"] in live}
    assert len(names)==len(live)
    out=args.out/str(number)
    stage=folder/str(number)
    stage.mkdir()
    for stem,face,bodies,assembled in jobs(number,names):
        print(number,stem,face,", ".join(bodies),flush=True)
        if args.selection_only:
            continue
        plan=s.edit("print_studio",action="plan",profile=dict(width=180,depth=180,height=180,margin=5,gap=3),
                    orientation=face,assembled=assembled,bodies=list(bodies.values()))
        report=plan["report"]
        print("Findings:",[(f["kind"],round(f.get("value",0),3)) for f in report["findings"]],flush=True)
        assert not plan["blocked"],report["findings"]
        assert not any(f["kind"]=="clearance" for f in report["findings"])
        count=report["plateCount"]
        places=report["placements"]
        assert count>0 and (not assembled or count==1)
        assert Counter(row["name"] for row in places)==Counter(bodies.keys())
        for page in range(1,count+1):
            label=stem if count==1 else f"{stem}-{page}"
            path=stage/f"{label}.3mf"
            s.edit("print_studio",action="write",reviewID=plan["reviewID"],plate=page,
                   path=str(path),acknowledgeWarnings=plan["needsAcknowledgment"])
            rows=[p for p in places if p["plate"]==page]
            faces=check_plate(path,{r["name"]:bodies[r["name"]] for r in rows},assembled)
            assert faces==sum(r["triangleCount"] for r in rows)
            print(path.name,len(rows),"objects",faces,"triangles",flush=True)
    if not args.selection_only:
        files=sorted(stage.glob("*.3mf"))
        out.mkdir(exist_ok=True,parents=True)
        if (not args.replace and any((out/p.name).exists() for p in files)):
            raise FileExistsError(f"Use a fresh directory or --replace for {out}")
        for path in files:
            copyfile(path,out/path.name)


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--out",type=Path,default=EXAMPLES/"prints")
    cli.add_argument("--audit",action="store_true",help="Check existing files against their assemblies offline")
    cli.add_argument("--selection-only",action="store_true",help="Check model assignments without exporting")
    cli.add_argument("--replace",action="store_true")
    cli.add_argument("--models",nargs="+",type=int,choices=list(NAMES))
    args=cli.parse_args()
    if args.audit:
        for number in args.models or NAMES:
            audit(number,args.out)
        raise SystemExit(0)
    with temp_client(args.app,name="Maker plates",isolate_home=True,timeout=600) as (client,folder):
        for number in args.models or NAMES:
            with DocSession.open_copy(client,EXAMPLES/filename(number),folder) as s:
                make(s,number,folder,args)
