import sys, re
from disasm import Dis
from capstone import *
path=sys.argv[1]; start=int(sys.argv[2],16); end=int(sys.argv[3],16); mode=sys.argv[4] if len(sys.argv)>4 else 'thumb'
d=Dis(path)
md=d.md_thumb if mode=='thumb' else d.md_arm
code=d.read(start,end-start)
regs={}
for ins in md.disasm(code,start):
    note=''
    m=ins.mnemonic; o=ins.op_str
    if m in ('bl','blx') and re.match(r'^#?0x[0-9a-f]+$',o):
        t=int(o.lstrip('#'),16)
        if t in d.plt: note='-> '+d.plt[t]
        elif t in d.fstart: note='-> func_%04x'%t
    mm=re.match(r'^(r\d+|ip|sb|sl|fp|lr), \[pc, #(-?0x[0-9a-f]+|\d+)\]$',o)
    if m in ('ldr','ldr.w') and mm:
        reg=mm.group(1); imm=int(mm.group(2),0); pc=ins.address+4
        la=(pc&~3)+imm if mode=='thumb' else ins.address+8+imm
        dd=d.read(la,4)
        if dd:
            v=int.from_bytes(dd,'little'); regs[reg]=(la,v)
            s=d.cstr(v)
            if s: note=f'@0x{la:x} -> 0x{v:x} "{s}"'
            elif v in d.got: note=f'@0x{la:x} -> GOT:{d.got[v]}'
            elif v in d.plt: note=f'@0x{la:x} -> PLT:{d.plt[v]}'
            else: note=f'@0x{la:x} -> 0x{v:x}'
    mm=re.match(r'^(r\d+|ip|sb|sl|fp|lr), pc(?:, #(-?0x[0-9a-f]+|\d+)|, (r\d+))?$',o)
    if m in ('add','adds','addw') and mm:
        reg=mm.group(1); base=ins.address+4+(0 if mode=='thumb' else 4)
        if mm.group(3) and mm.group(3) in regs:
            la,v=regs[mm.group(3)]; eff=(base+v)&0xffffffff
        elif mm.group(2) is not None: eff=(base+int(mm.group(2),0))&0xffffffff
        elif reg in regs:
            la,v=regs[reg]; eff=(base+v)&0xffffffff
        else: eff=None
        if eff is not None:
            regs[reg]=(0,eff); s=d.cstr(eff)
            if s: note=f'=> 0x{eff:x} "{s}"'
            elif eff in d.got: note=f'=> GOT:{d.got[eff]}'
            elif eff in d.plt: note=f'=> PLT:{d.plt[eff]}'
            else: note=f'=> 0x{eff:x}'
    mm=re.match(r'^(r\d+|ip|sb|sl|fp|lr), \[(r\d+|ip|sb|sl|fp|lr)(?:, #(-?0x[0-9a-f]+|\d+))?\]$',o)
    if m in ('ldr','ldr.w') and mm and mm.group(2) in regs:
        ry=mm.group(2); off=int(mm.group(3),0) if mm.group(3) else 0
        la,v=regs[ry]
        if la==0 and (v+off) in d.got: note=f'=> GOT:{d.got[v+off]}'
    print(f"{ins.address:04x}: {m:8s} {o}"+(f"    ; {note}" if note else ""))
