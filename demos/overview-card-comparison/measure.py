"""Read the visible edge of the Payments report from real recorded frame timestamps."""
import json
from pathlib import Path
import subprocess
import sys

import cv2
import numpy as np

root=Path(sys.argv[1])
aligned=json.loads((root/"aligned.json").read_text())
report={}
for driver in ["timeline","composited"]:
    source=root/driver/"source.mp4"
    frames=json.loads(subprocess.check_output(["ffprobe","-v","error","-select_streams","v:0","-show_frames",
        "-show_entries","frame=best_effort_timestamp_time","-of","json",source]))["frames"]
    pts=[float(f["best_effort_timestamp_time"]) for f in frames]
    cue=aligned[driver]["load"]
    W,H=640,430
    cmd=["ffmpeg","-v","error","-i",source,"-vf",f"crop=2560:1720:640:220,scale={W}:{H},format=rgb24",
         "-fps_mode","passthrough","-f","rawvideo","-pix_fmt","rgb24","-"]
    process=subprocess.Popen(cmd,stdout=subprocess.PIPE)
    samples=[]
    color=None
    for t in pts:
        data=process.stdout.read(W*H*3)
        if len(data)!=W*H*3:raise ValueError("Missing optical frame")
        img=np.frombuffer(data,np.uint8).reshape(H,W,3)
        if cue["marker"]-.1<=t<=cue["settled"]+.24:
            samples.append((t,img.copy()))
    if process.wait()!=0:raise RuntimeError("Decoder failed")
    # Flat blue left edge of the selected wallet report in the final settled frame.
    x,y=(int(v*.5) for v in cue["after"]["wallet-brief"][0])
    color=np.median(samples[-1][1][y+20:y+30,x+4:x+7],axis=(0,1))
    rows=[]
    for t,img in samples:
        diff=np.max(np.abs(img.astype(np.int16)-color),axis=2)
        mask=(diff<12).astype(np.uint8)
        mask[:58,:]=0; mask[345:,:]=0
        n,labels,stats,centroids=cv2.connectedComponentsWithStats(mask)
        best=max((i for i in range(1,n) if stats[i,4]>300),key=lambda i:stats[i,4],default=None)
        left=int(stats[best,0]) if best is not None else None
        rows.append({"pts":t,"edge":left})
    hold=[f for f in rows if cue["holdStart"] <= f["pts"] <= cue["holdEnd"]]
    report[driver]={"referenceRGB":color.tolist(),"width":W,"coordinates":"window scaled to 640px wide",
                    "holdStart":cue["holdStart"],"holdEnd":cue["holdEnd"],"hold":hold,"samples":rows}
    print(driver,'color',color,'in hold',hold,'range',[(round(f['pts']-cue['marker'],3),f['edge']) for f in rows[:20]])
(root/"optical.json").write_text(json.dumps(report,indent=2)+"\n")
