import zipfile, os

src = 'charge-enhanced'
out = 'charge-enhanced_v3.4_kernelSU.zip'
ub = open('ub.bin', 'rb').read()
us = open('us.bin', 'rb').read()

with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    # META-INF 目录 + 标准 Magisk/KSU installer
    for d in ['META-INF/', 'META-INF/com/', 'META-INF/com/google/', 'META-INF/com/google/android/']:
        zi = zipfile.ZipInfo(d, date_time=(1980, 1, 1, 0, 0, 0))
        zi.external_attr = (0o40755) << 16
        zi.compress_type = zipfile.ZIP_STORED
        z.writestr(zi, b'')
    for arc, data, mode in [
        ('META-INF/com/google/android/update-binary', ub, 0o100755),
        ('META-INF/com/google/android/updater-script', us, 0o100644),
    ]:
        zi = zipfile.ZipInfo(arc, date_time=(1980, 1, 1, 0, 0, 0))
        zi.external_attr = mode << 16
        zi.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(zi, data)
    # 模块目录条目
    for root, ds, fs in os.walk(src):
        ds.sort()
        for d in ds:
            arc = os.path.relpath(os.path.join(root, d), src).replace(os.sep, '/') + '/'
            zi = zipfile.ZipInfo(arc, date_time=(1980, 1, 1, 0, 0, 0))
            zi.external_attr = (0o40755) << 16
            zi.compress_type = zipfile.ZIP_STORED
            z.writestr(zi, b'')
    # 模块文件
    for root, ds, fs in os.walk(src):
        ds.sort()
        for f in sorted(fs):
            p = os.path.join(root, f)
            arc = os.path.relpath(p, src).replace(os.sep, '/')
            zi = zipfile.ZipInfo(arc, date_time=(1980, 1, 1, 0, 0, 0))
            zi.external_attr = (0o100755 if f.endswith('.sh') else 0o100644) << 16
            zi.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(zi, open(p, 'rb').read())

z = zipfile.ZipFile(out)
names = z.namelist()
print('module.prop在根:', 'module.prop' in names)
print('installer:', 'META-INF/com/google/android/update-binary' in names)
print('总条目:', len(names), '| 大小:', os.path.getsize(out))
