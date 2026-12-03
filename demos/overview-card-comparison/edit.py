"""Make a frame-held side-by-side edit from capture clock markers."""
import json
from pathlib import Path
import subprocess
import sys
from PIL import Image, ImageDraw, ImageFont

root=Path(sys.argv[1]).resolve()
edit=Path(sys.argv[2]).resolve()
edit.mkdir(parents=True,exist_ok=False)
aligned=json.loads((root/"aligned.json").read_text())
def run(args):
    subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-nostdin","-y",*map(str,args)],check=True)
def probe(path):
    return json.loads(subprocess.check_output(["ffprobe","-v","error","-select_streams","v:0","-show_entries",
        "stream=nb_frames,width,height,duration,r_frame_rate","-of","json",path]))["streams"][0]

ch="Hiragino Sans GB.ttc"
cn=Path("/System/Library/Fonts")/ch
latin=Path("/System/Library/Fonts/HelveticaNeue.ttc")
def font(size,strong=False,western=False):
    return ImageFont.truetype(str(latin if western else cn),size,index=1 if strong else 0)
ink=(31,33,34)
muted=(81,87,89)
def plate(name,title,caption,rate):
    img=Image.new("RGB",(3840,2160),(245,245,241))
    draw=ImageDraw.Draw(img)
    draw.text((96,93),"Chief  /  Overview",font=font(49,western=True),fill=muted)
    draw.text((89,170),title,font=font(103,True),fill=ink)
    draw.text((3744,190),rate,anchor="ra",font=font(57),fill=ink)
    for left,phase,driver in [(96,"迁移前","SwiftUI TimelineView"),(1952,"迁移后","Core Animation")]:
        draw.text((left,427),phase,font=font(66,True),fill=ink)
        draw.text((left+237,451),driver,font=font(43,western=True),fill=muted)
    draw.line((96,1872,3744,1872),fill=(204,207,203),width=2)
    draw.text((96,1934),caption,font=font(48),fill=muted)
    dst=edit/(name+".png")
    img.save(dst)
    return dst

# Each tile contains the native 1280 x 860-point window and a narrow sleeve of its real desktop.
for driver in ("timeline","composited"):
    run(["-i",root/driver/"source.mp4","-vf",
         "fps=60:round=up,crop=2688:1824:576:168,scale=1792:1216:flags=lanczos,setsar=1",
         "-an","-threads","4","-c:v","libx264","-preset","veryfast","-crf","14","-pix_fmt","yuv420p",edit/(driver+".mp4")])
# lead and tail are source frames around the optical input marker. Slow motion repeats real frames.
scenes=[
    ("filter","筛选 Payments","Checkout 从 12 张卡片筛到 3 张。蓝色的 Wallet 报告卡会从右侧进入。",30,61,1),
    ("restore","返回 Checkout","从 Payments 回到全部卡片。",15,57,1),
    ("directory","切换到 API Platform","两个目录没有共有卡片。观察旧卡退场和第一批新卡出现的时间。",20,65,1),
    ("back","切回 Checkout","同一组报告、任务和封面重新进入画布。",16,65,1),
    ("load","主线程暂停 130 ms","两版都在动画开始约 105 ms 后暂停主线程。看蓝色报告卡的左边缘。",28,63,1),
    ("load","主线程暂停 130 ms","同一段录像放慢四倍。只重复实录帧，保留停顿。",6,32,4),
    ("reverse","切到一半，返回 Payments","从 Payments 返回全部卡片，动画开始 170 ms 后再次选择 Payments。",21,74,1)
]
offset=0
chapters=[]
segments=[]
for i,(name,title,caption,lead,tail,factor) in enumerate(scenes):
    label=f"{i+1:02d}-{name}"
    count=(lead+tail)*factor
    matte=plate(label,title,caption,"原速  1×" if factor==1 else "慢放  0.25×")
    graph=[]
    for index,driver in enumerate(("timeline","composited")):
        marker=round(60*aligned[driver][name]["marker"])
        start=marker-lead
        graph.append(f"[{index}:v]trim=start_frame={start}:end_frame={marker+tail},setpts=(PTS-STARTPTS)*{factor},fps=60:round=up,tpad=stop_mode=clone:stop_duration=0.1,trim=end_frame={count}[v{index}]")
    graph.extend(["[2:v][v0]overlay=x=96:y=566:shortest=1[a]","[a][v1]overlay=x=1952:y=566:shortest=1,format=yuv420p[out]"])
    target=edit/(label+".mp4")
    run(["-threads","3","-i",edit/"timeline.mp4","-threads","3","-i",edit/"composited.mp4",
         "-loop","1","-framerate","60","-i",matte,"-filter_complex_threads","4","-filter_complex",";".join(graph),
         "-map","[out]","-frames:v",count,"-an","-threads","6","-c:v","libx264","-preset","veryfast",
         "-crf","16","-g","120","-pix_fmt","yuv420p",target])
    actual=int(probe(target)["nb_frames"])
    if actual!=count:raise ValueError(f"Unexpected chapter length: {actual} rather than {count}")
    chapters.append({"case":name,"title":title,"start":offset/60,"frames":count,"speed":1/factor,"marker":(offset+lead*factor)/60})
    segments.append(target.name)
    offset+=count
    print(label,count,"frames",flush=True)
manifest=edit/"segments.txt"
manifest.write_text("".join("file '"+s+"'\n" for s in segments))
run(["-f","concat","-safe","0","-i",manifest,"-c","copy","-movflags","+faststart",edit/"overview-comparison.mp4"])
(edit/"chapters.json").write_text(json.dumps(chapters,indent=2,ensure_ascii=False)+"\n")
print(probe(edit/"overview-comparison.mp4"),flush=True)
