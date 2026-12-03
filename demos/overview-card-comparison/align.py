"""Map mounted selection receipts to the first recorded bright sync-marker frame."""
from pathlib import Path
import json
import subprocess
import sys

def markers(path):
    timestamps = json.loads(subprocess.check_output(["ffprobe","-v","error","-select_streams","v:0",
        "-show_frames","-show_entries","frame=best_effort_timestamp_time","-of","json",path]))["frames"]
    pts = [float(f["best_effort_timestamp_time"]) for f in timestamps]
    data = subprocess.check_output(["ffmpeg","-v","error","-i",path,"-vf","crop=8:8:76:72,scale=1:1,format=gray",
        "-fps_mode","passthrough","-f","rawvideo","-pix_fmt","gray","-"])
    if len(data) != len(pts):
        raise ValueError(f"Timestamp/pixel counts differ in {path}: {len(data)}, {len(pts)}")
    previous = False
    rising = []
    for stamp,value in zip(pts,data):
        on = value > 180
        if on and not previous:
            rising.append(stamp)
        previous = on
    return pts, rising

if __name__ == "__main__":
    root = Path(sys.argv[1]).resolve()
    aligned = {}
    for driver in ["timeline","composited"]:
        lane = root/driver
        cues = json.loads((lane/"cues.json").read_text())
        pts,rising = markers(lane/"source.mp4")
        if len(cues) != len(rising):
            raise ValueError(f"Expected {len(cues)} input markers for {driver}, found {rising}")
        aligned[driver] = {}
        for c,t in zip(cues,rising):
            aligned[driver][c["name"]]={
                "marker":t,"starts":[round(t+s-c["input"],5) for s in c["starts"]],
                "settled":round(t+c["settled"]-c["input"],5),
                "before":c["before"],"after":c["after"],
                **{k:round(t+c[k]-c["input"],5) for k in ["holdStart","holdEnd","secondInput"] if k in c}
            }
        print(driver, len(pts),rising)
        print("load", {k:v for k,v in aligned[driver]["load"].items() if k not in ("before","after")})
    (root/"aligned.json").write_text(json.dumps(aligned,indent=2)+"\n")
