#!/usr/bin/env python3
"""Record one motion cycle per study with the MacCad renderer, then join the native H.264 clips."""
import argparse
import json
import subprocess
from pathlib import Path
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, temp_client
from toymaker import filename

ORDER = [308,309,310,312,311,314,313,315]


def film(app, out):
    with temp_client(app, "--mcp-mode", "headless", name="Toymaker film", isolate_home=True, timeout=300) as (client, folder):
        for n in ORDER:
            model=EXAMPLES/filename(n)
            title=json.loads((model/"manifest.json").read_text())["savedCameraViews"][0]
            with DocSession.open_copy(client,model,folder) as doc:
                assert not doc.opened["rebuildIssues"]
                doc.call("saved_view",action="recall",viewID=title["id"])
                take=folder/f"{n}.mp4"
                # The carousel horses move through one full bounce in half a revolution.
                shot=doc.edit("export_animation",mode="compound",path=str(take),seconds=2,fps=24,
                              driveTurns=.5 if n==315 else 1)
                assert shot["frames"]==48
                print(n,title["name"],take.stat().st_size,flush=True)
        index=folder/"clips.txt"
        index.write_text("".join(f"file '{n}.mp4'\n" for n in ORDER))
        movie=folder/"toymaker.mp4"
        subprocess.run(["ffmpeg","-loglevel","error","-f","concat","-i",str(index),"-c","copy",
                        "-movflags","+faststart",str(movie)],check=True)
        result=json.loads(subprocess.check_output(["ffprobe","-v","error","-of","json",
                         "-show_entries","stream=nb_frames,width,height,duration",str(movie)]))["streams"][0]
        assert int(result["nb_frames"])==384 and abs(float(result["duration"])-16)<.01
        assert (result["width"],result["height"])==(1920,1080)
        print(result,movie.stat().st_size)
        with out.open("xb") as f:
            f.write(movie.read_bytes())


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("out",type=Path)
    p.add_argument("--app",default=DEFAULT_APP)
    a=p.parse_args()
    if a.out.exists():
        p.error("Choose a new output file.")
    film(a.app,a.out)

