import subprocess, re, sys, json
IMG="/workspace/default/v168/android/system.img"
pat=re.compile(r'^\s*(\d+)\s+(\d+)\s+\(\s*\d+\)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s+(.*)$')
def ls(path):
    r=subprocess.run(["debugfs","-R",f"ls -l {path}",IMG],capture_output=True,text=True)
    out=[]
    for line in r.stdout.splitlines():
        m=pat.match(line)
        if not m: continue
        ino,mode,uid,gid,size,date,time,name=m.groups()
        out.append(dict(ino=int(ino),mode=int(mode,8),uid=int(uid),gid=int(gid),size=int(size),name=name))
    return out
res={}
def rec(path):
    ents=ls(path)
    res[path]=ents
    for e in ents:
        if e['name'] in ('.','..'): continue
        if (e['mode']&0o170000)==0o040000:
            rec(path.rstrip('/')+'/'+e['name'])
rec('/')
json.dump(res,open('tree.json','w'))
print(len(res),"dirs",sum(len(v) for v in res.values()),"entries")
