#!/usr/bin/env python3
"""打包 vnt2tunkit 模块 zip：正斜杠路径、LF/BOM 检查、排除运行时文件。"""
import pathlib, re, sys, zipfile
root = pathlib.Path(__file__).resolve().parent
ver = re.search(r'^version=(.+)$', (root/'module.prop').read_text(encoding='utf-8'), re.M).group(1).strip()
# webroot/index.html 由面板单文件 + ksu 桥 shim 生成，避免两份面板漂移：
# 宿主直接渲染本地文件、API 走 root 桥执行 api.sh，不跳转 http 面板，
# 部分宿主 WebView 会拦截明文页面（ERR_CLEARTEXT_NOT_PERMITTED）。
panel = (root/'files/web/index.html').read_text(encoding='utf-8')
shim = (root/'webroot/shim.html').read_text(encoding='utf-8')
marker = '<script>\nvar API'
assert marker in panel, 'panel script marker missing'
(root/'webroot/index.html').write_text(panel.replace(marker, shim + marker, 1), encoding='utf-8', newline='\n')
print('webroot/index.html generated from files/web/index.html + webroot/shim.html')
out = root / f'vnt2tunkit-v{ver}.zip'
include_roots = ['module.prop','service.sh','uninstall.sh','README.md','CHANGELOG.md','LICENSE','NOTICE','META-INF','webroot','files']
exclude_parts = {'.git','state','log','__pycache__'}
exclude_names = {'web_token','active.conf','active.route'}
text_ext = {'.sh','.conf','.route','.html','.md','.prop','.txt','.json','.yml'}
files=[]
for r in include_roots:
    p=root/r
    if not p.exists(): continue
    for f in ([p] if p.is_file() else sorted(p.rglob('*'))):
        if not f.is_file(): continue
        rel=f.relative_to(root)
        if exclude_parts & set(rel.parts): continue
        if f.name in exclude_names: continue
        if '.bak' in f.name: continue
        files.append((f, rel.as_posix()))
bad=[]
for f,rel in files:
    if f.suffix in text_ext or f.name in ('module.prop','updater-script','LICENSE','NOTICE'):
        data=f.read_bytes()
        if data.startswith(b'\xef\xbb\xbf'): bad.append(rel+': BOM')
        if b'\r\n' in data: bad.append(rel+': CRLF')
if bad:
    print('LF/BOM check failed:'); [print(' ',b) for b in bad]; sys.exit(1)
with zipfile.ZipFile(out,'w',zipfile.ZIP_DEFLATED) as z:
    for f,rel in files: z.write(f, rel)
print(f'built {out.name}: {len(files)} files')
with zipfile.ZipFile(out) as z:
    names=z.namelist()
    assert any(n.startswith('META-INF/') for n in names), 'META-INF missing'
    assert 'module.prop' in names
    assert not any('\\' in n for n in names), 'backslash path'
    print('zip ok, META-INF at root, forward slashes')
