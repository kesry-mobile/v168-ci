import sys, os
from elftools.elf.elffile import ELFFile
for p in sys.argv[1:]:
    with open(p,'rb') as f:
        e=ELFFile(f)
        h=e.header
        print("="*70)
        print(p, os.path.getsize(p), "bytes")
        print(f"  class={h['e_ident']['EI_CLASS']} data={h['e_ident']['EI_DATA']} type={h['e_type']} machine={h['e_machine']} entry=0x{h['e_entry']:x}")
        for s in e.iter_sections():
            if s.name in ('.comment','.note.android.ident','.note.gnu.build-id'):
                d=s.data()
                if s.name=='.comment': print("  .comment:", d.replace(b'\0',b' ').decode('latin1').strip())
        # dynamic
        for s in e.iter_sections():
            if s.name=='.dynamic':
                tags=[]
                for t in s.iter_tags():
                    if t.entry.d_tag in ('DT_NEEDED','DT_SONAME','DT_RPATH','DT_RUNPATH'): tags.append((t.entry.d_tag, t.needed if t.entry.d_tag=='DT_NEEDED' else (t.soname if t.entry.d_tag=='DT_SONAME' else t.rpath)))
                print("  NEEDED/SONAME:", tags)
        syms=[]
        for s in e.iter_sections():
            if s.name in ('.dynsym','.symtab'):
                for sym in s.iter_symbols():
                    if sym.name and sym['st_info']['type']!='STT_FILE':
                        syms.append((sym.name, sym['st_value'], sym['st_size'], sym['st_info']['type'], sym['st_info']['bind'], 'UND' if sym['st_shndx']=='SHN_UNDEF' else 'DEF', s.name))
        print(f"  symbols: {len(syms)}")
        open('/workspace/default/v168/temp/wmt-userspace-b/syms_'+os.path.basename(p)+'.txt','w').write("\n".join(f"{a[6]:7} {a[4]:6} {a[3]:8} 0x{a[1]:08x} {a[2]:6} {a[0]}" for a in sorted(syms,key=lambda x:(x[1],x[0]))))
        secs=[(s.name, s['sh_addr'], s['sh_size'], s['sh_type']) for s in e.iter_sections() if s['sh_size']]
        print("  sections:", ", ".join(f"{n}@0x{a:x}(0x{sz:x})" for n,a,sz,t in secs if n in ('.text','.plt','.data','.rodata','.bss','.init_array','.got','.ARM.exidx','.dynsym','.dynstr')))
