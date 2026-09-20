import ctypes, io, os, platform, plistlib, shutil, struct, subprocess, tempfile, unittest, zipfile
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
INFO={'CFBundleIdentifier':'com.example.demo','CFBundleName':'Demo','CFBundleExecutable':'Demo','CFBundleShortVersionString':'1.2'}

def archive(compression=zipfile.ZIP_DEFLATED,binary=False,extra=(),executable=True):
    out=io.BytesIO()
    with zipfile.ZipFile(out,'w',compression) as z:
        z.writestr('Payload/Demo.app/Info.plist',plistlib.dumps(INFO,fmt=plistlib.FMT_BINARY if binary else plistlib.FMT_XML))
        if executable:z.writestr('Payload/Demo.app/Demo',b'fixture executable -- not installable')
        for name,body in extra:z.writestr(name,body)
    return out.getvalue()

class InspectorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp=tempfile.TemporaryDirectory()
        suffix='.dylib' if platform.system()=='Darwin' else '.so'
        lib=Path(cls.temp.name)/('libinspector'+suffix)
        cc=os.environ.get('CC') or shutil.which('cc') or shutil.which('gcc')
        subprocess.run([cc,'-dynamiclib' if platform.system()=='Darwin' else '-shared','-fPIC','-Wall','-Wextra','-Werror','-O2',str(ROOT/'VelaIPA/Native/IPAInspector.c'),'-lz','-o',str(lib)],check=True)
        cls.lib=ctypes.CDLL(str(lib))
        cls.lib.vela_read_ipa.argtypes=[ctypes.c_char_p,ctypes.POINTER(ctypes.c_void_p),ctypes.POINTER(ctypes.c_size_t),ctypes.POINTER(ctypes.c_void_p),ctypes.c_char_p,ctypes.c_size_t]
        cls.lib.vela_free.argtypes=[ctypes.c_void_p]
        cls.lib.vela_has_entry.argtypes=[ctypes.c_char_p,ctypes.c_char_p]
    @classmethod
    def tearDownClass(cls):cls.temp.cleanup()
    def inspect(self,raw):
        p=Path(self.temp.name)/'sample.ipa';p.write_bytes(raw)
        data=ctypes.c_void_p();size=ctypes.c_size_t();root=ctypes.c_void_p();error=ctypes.create_string_buffer(256)
        ok=self.lib.vela_read_ipa(os.fsencode(p),ctypes.byref(data),ctypes.byref(size),ctypes.byref(root),error,256)
        result=(ok,ctypes.string_at(data,size.value) if data.value else None,ctypes.string_at(root).decode() if root.value else None,error.value.decode())
        self.lib.vela_free(data);self.lib.vela_free(root)
        return result
    def test_deflated(self):
        ok,data,root,_=self.inspect(archive());self.assertEqual(ok,1);self.assertEqual(plistlib.loads(data),INFO);self.assertEqual(root,'Payload/Demo.app')
    def test_stored(self):self.assertEqual(self.inspect(archive(zipfile.ZIP_STORED))[0],1)
    def test_binary_plist(self):self.assertEqual(plistlib.loads(self.inspect(archive(binary=True))[1]),INFO)
    def test_html_disguised_as_ipa(self):self.assertEqual(self.inspect(b'<html>403 Forbidden</html>')[0],0)
    def test_empty(self):self.assertEqual(self.inspect(b'')[0],0)
    def test_truncated(self):self.assertEqual(self.inspect(archive()[:-12])[0],0)
    def test_appended_garbage(self):self.assertEqual(self.inspect(archive()+b'garbage')[0],0)
    def test_generic_zip(self):
        b=io.BytesIO()
        with zipfile.ZipFile(b,'w') as z:z.writestr('file.txt','not an app')
        self.assertEqual(self.inspect(b.getvalue())[0],0)
    def test_multiple_main_apps(self):self.assertEqual(self.inspect(archive(extra=[('Payload/Other.app/Info.plist',plistlib.dumps(INFO))]))[0],0)
    def test_nested_extension_is_not_second_main(self):self.assertEqual(self.inspect(archive(extra=[('Payload/Demo.app/PlugIns/Share.appex/Info.plist',plistlib.dumps(INFO))]))[0],1)
    def test_traversal_name(self):self.assertEqual(self.inspect(archive(extra=[('../outside','bad')]))[0],0)
    def test_crc_failure(self):
        b=bytearray(archive(zipfile.ZIP_STORED));i=b.index(b'PK\x01\x02');struct.pack_into('<I',b,i+16,123)
        self.assertEqual(self.inspect(b)[0],0)
    def test_zip64_markers(self):
        b=bytearray(archive());i=b.rindex(b'PK\x05\x06');struct.pack_into('<I',b,i+16,0xffffffff)
        self.assertEqual(self.inspect(b)[0],0)
    def test_oversized_plist(self):
        b=bytearray(archive());i=b.index(b'PK\x01\x02');struct.pack_into('<I',b,i+24,4194305)
        self.assertEqual(self.inspect(b)[0],0)
    def test_multipart(self):
        b=bytearray(archive());i=b.rindex(b'PK\x05\x06');struct.pack_into('<H',b,i+4,1)
        self.assertEqual(self.inspect(b)[0],0)
    def test_local_filename_mismatch(self):
        b=bytearray(archive());b[30]=ord('X');self.assertEqual(self.inspect(b)[0],0)
    def test_encrypted_zip_flag(self):
        b=bytearray(archive());i=b.index(b'PK\x01\x02');struct.pack_into('<H',b,i+8,1)
        self.assertEqual(self.inspect(b)[0],0)
    def test_unsupported_compression(self):
        b=bytearray(archive());i=b.index(b'PK\x01\x02');struct.pack_into('<H',b,i+10,99);struct.pack_into('<H',b,8,99)
        self.assertEqual(self.inspect(b)[0],0)
    def test_executable_entry_present(self):
        self.inspect(archive());p=os.fsencode(Path(self.temp.name)/'sample.ipa')
        self.assertEqual(self.lib.vela_has_entry(p,b'Payload/Demo.app/Demo'),1)
    def test_executable_entry_missing(self):
        self.inspect(archive(executable=False));p=os.fsencode(Path(self.temp.name)/'sample.ipa')
        self.assertEqual(self.lib.vela_has_entry(p,b'Payload/Demo.app/Demo'),0)

if __name__=='__main__':unittest.main()

