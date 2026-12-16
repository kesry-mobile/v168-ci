import sys, re
from elftools.elf.elffile import ELFFile
from capstone import *

def prel31(w, addr):
    v=w&0x7fffffff
    if v&0x40000000: v-=0x80000000
    return (addr+v)&0xffffffff

class Dis:
    def __init__(self,path):
        self.f=open(path,'rb'); self.e=ELFFile(self.f)
        self.sections=[(s.name,s['sh_addr'],s['sh_size'],s.data()) for s in self.e.iter_sections()]
        self.sym={}
        ds=self.e.get_section_by_name('.dynsym')
        self.dynsym=[s.name for s in ds.iter_symbols()]
        # got map
        self.got={}
        for rn in ('.rel.plt','.rel.dyn'):
            sec=self.e.get_section_by_name(rn)
            if not sec: continue
            for r in sec.iter_relocations():
                si=r['r_info_sym']
                if si: self.got[r['r_offset']]=self.dynsym[si]
        # plt map
        self.plt={}
        plt=self.e.get_section_by_name('.plt'); rp=self.e.get_section_by_name('.rel.plt')
        if plt and rp:
            for i,r in enumerate(rp.iter_relocations()):
                a=plt['sh_addr']+20+12*i
                self.plt[a]=self.dynsym[r['r_info_sym']] if r['r_info_sym'] else '?'
        # funcs from exidx
        self.funcs=[]; self.arm_funcs=set()
        ex=self.e.get_section_by_name('.ARM.exidx')
        if ex:
            d=ex.data(); a=ex['sh_addr']
            for i in range(0,len(d),8):
                w0=int.from_bytes(d[i:i+4],'little'); w1=int.from_bytes(d[i+4:i+8],'little')
                t=prel31(w0,a+i)
                self.funcs.append((t&~1,w1))
        self.funcs=sorted(set(self.funcs))
        self.fstart={f for f,w in self.funcs}
        self.md_thumb=Cs(CS_ARCH_ARM,CS_MODE_THUMB|CS_MODE_V8)
        self.md_arm=Cs(CS_ARCH_ARM,CS_MODE_ARM)
        self.md_thumb.detail=True; self.md_arm.detail=True
        self.text=self.e.get_section_by_name('.text')
    def read(self,addr,n=4):
        for name,a,sz,d in self.sections:
            if a<=addr and addr+n<=a+sz: return d[addr-a:addr-a+n]
        return None
    def cstr(self,addr,maxlen=200):
        d=self.read(addr,maxlen)
        if not d: return None
        z=d.find(b'\0')
        if z<0: return None
        s=d[:z]
        if len(s)>=2 and all(32<=c<127 for c in s): return s.decode()
        return None
    def sym_at(self,addr):
        if addr in self.plt: return 'PLT:'+self.plt[addr]
        if addr in self.got: return 'GOT:'+self.got[addr]
        return None
    def disasm_func(self,start,mode='thumb'):
        # end = next func start or text end
        nxt=self.text['sh_addr']+self.text['sh_size']
        for f,w in self.funcs:
            if f>start: nxt=min(nxt,f); break
        code=self.read(start,nxt-start)
        md=self.md_thumb if mode=='thumb' else self.md_arm
        out=[]
        regs={}
        for ins in md.disasm(code,start):
            note=''
            m=ins.mnemonic; o=ins.op_str
            # bl target
            if m in ('bl','blx') and re.match(r'^#?0x[0-9a-f]+$',o):
                t=int(o.lstrip('#'),16)
                if t in self.plt: note='-> '+self.plt[t]
                elif t in self.fstart: note='-> func_%04x'%t
            # ldr literal
            mm=re.match(r'^(r\d+|ip|sb|sl|fp|lr), \[pc, #(-?0x[0-9a-f]+|\d+)\]$',o)
            if m in ('ldr','ldr.w') and mm:
                reg=mm.group(1); imm=int(mm.group(2),0)
                pc=ins.address+4
                if mode=='thumb': la=(pc&~3)+imm
                else: la=ins.address+8+imm
                d=self.read(la,4)
                if d:
                    v=int.from_bytes(d,'little')
                    regs[reg]=(la,v)
                    s=self.cstr(v)
                    if s: note=f'@0x{la:x} -> 0x{v:x} "{s}"'
                    elif v in self.got: note=f'@0x{la:x} -> GOT:{self.got[v]}'
                    elif v in self.plt: note=f'@0x{la:x} -> PLT:{self.plt[v]}'
                    elif v in self.fstart: note=f'@0x{la:x} -> func_{v:04x}'
                    elif 0x2a58<=v<0x2a58+0xbf8 and 'wmt_loader' in sys.argv[0]: pass
                    else: note=f'@0x{la:x} -> 0x{v:x}'
            # add reg, pc / add reg, pc, #imm / add reg, pc, reg
            mm=re.match(r'^(r\d+|ip|sb|sl|fp|lr), pc(?:, #(-?0x[0-9a-f]+|\d+)|, (r\d+))?$',o)
            if m in ('add','adds','addw') and mm:
                reg=mm.group(1)
                base=ins.address+4+(0 if mode=='thumb' else 4)
                if mm.group(3) and mm.group(3) in regs:
                    la,v=regs[mm.group(3)]
                    eff=(base+v)&0xffffffff
                elif mm.group(2) is not None:
                    eff=(base+int(mm.group(2),0))&0xffffffff
                elif reg in regs:
                    la,v=regs[reg]; eff=(base+v)&0xffffffff
                else: eff=None
                if eff is not None:
                    regs[reg]=(0,eff)
                    s=self.cstr(eff)
                    if s: note=f'=> 0x{eff:x} "{s}"'
                    elif eff in self.got: note=f'=> GOT:{self.got[eff]}'
                    elif eff in self.plt: note=f'=> PLT:{self.plt[eff]}'
                    else: note=f'=> 0x{eff:x}'
            # ldr rX, [rY, #imm] where rY tracked to GOT
            mm=re.match(r'^(r\d+|ip|sb|sl|fp|lr), \[(r\d+|ip|sb|sl|fp|lr)(?:, #(-?0x[0-9a-f]+|\d+))?\]$',o)
            if m in ('ldr','ldr.w') and mm and mm.group(2) in regs:
                ry=mm.group(2); off=int(mm.group(3),0) if mm.group(3) else 0
                la,v=regs[ry]
                if la==0 and (v+off) in self.got:
                    note=f'=> GOT:{self.got[v+off]}'
                    regs[mm.group(1)]=(0,v+off)
            out.append((ins.address,ins.size,m,o,note))
        return out

def main():
    path=sys.argv[1]; out=sys.argv[2]
    d=Dis(path)
    lines=[]
    for f,w in d.funcs:
        mode='arm' if (w==1 and f==d.e.header['e_entry']) else 'thumb'
        lines.append(f"\n===== func_0x{f:04x} ({mode}) =====")
        try:
            for a,sz,m,o,note in d.disasm_func(f,mode):
                s=f"{a:04x}: {m:8s} {o}"
                if note: s+=f"    ; {note}"
                lines.append(s)
        except Exception as ex:
            lines.append(f"  <error {ex}>")
    open(out,'w').write("\n".join(lines))
    print(path,"->",out,len(lines),"lines,",len(d.funcs),"funcs")
if __name__=='__main__': main()
