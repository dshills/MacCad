"""Time Field Fit through a single headless client with reproducible scan data."""
import argparse
import json
import random
from statistics import median
from time import perf_counter

from maccad_mcp import DocSession, EXAMPLES, temp_client

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app")
parser.add_argument("--runs",type=int,default=9)
options=parser.parse_args()
if options.runs < 1:
    parser.error("--runs must be positive")

with temp_client(options.app, "--mcp-mode", "headless", name="Field Fit timing", isolate_home=True) as (client,folder):
    doc=DocSession.open_copy(client,EXAMPLES/"385 Bronica Field Kit.maccad",folder)
    def measure(label,region):
        elapsed=[]
        evidence=[]
        for i in range(options.runs+1):
            args = region(i)
            start=perf_counter()
            result=doc.edit("scan_studio",action="measureRim",clearanceMM=0.3+i*0.01,
                            cornerMM=2.5+0.1*i, depthMM=10, **args)["rim"]
            if i:
                elapsed.append((perf_counter()-start)*1000)
            evidence.append([result[k] for k in ("centerMM","samples","envelopeMM","openingMM")]
                            +[[r["axis"],r["endSpreadMM"]] for r in result["readings"]])
        print(json.dumps(dict(label=label,medianMS=median(elapsed),elapsedMS=elapsed,evidence=evidence)),flush=True)
    measure("Bronica 280",lambda i:{})
    path=folder/"field.xyz"
    rng=random.Random(379)
    with path.open("w") as f:
        for j in range(300000):
            x,y,z = rng.uniform(-50,50),rng.uniform(-40,40),rng.uniform(-10,0)
            if j%2: x=(-50 if j%4==1 else 50)+rng.uniform(-0.05,0.05)
            else: y=(-40 if j%4==2 else 40)+rng.uniform(-0.05,0.05)
            f.write(f"{x:.6f} {y:.6f} {z:.6f}\n")
    doc.edit("scan_studio",action="load",path=str(path),preview=False)
    measure("Changing region 300k",lambda i:dict(regionMinMM=[-51,-41,-10+i*0.01],regionMaxMM=[51,41,0]))
    measure("Changing fit 300k",lambda i:{})
