import sys,re
def strings(data, minlen=4):
    out=[]; cur=b''; start=0
    for i,b in enumerate(data):
        if 32<=b<127:
            if not cur: start=i
            cur+=bytes([b])
        else:
            if len(cur)>=minlen: out.append((start,cur.decode('ascii')))
            cur=b''
    if len(cur)>=minlen: out.append((start,cur.decode('ascii')))
    return out
if __name__=='__main__':
    for p in sys.argv[1:]:
        d=open(p,'rb').read()
        for off,s in strings(d):
            print(f"{off:08x} {s}")
