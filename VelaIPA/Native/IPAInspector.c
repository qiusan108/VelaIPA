#include "IPAInspector.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <zlib.h>

static uint16_t u16(const unsigned char *p) { return p[0] | ((uint16_t)p[1] << 8); }
static uint32_t u32(const unsigned char *p) { return u16(p) | ((uint32_t)u16(p+2) << 16); }
static int fail(char *e, size_t n, const char *s) { if (n) snprintf(e,n,"%s",s); return 0; }
static int readat(FILE *f, uint64_t pos, void *out, size_t n) {
    return pos <= 0x7fffffffffffffffULL && !fseeko(f,(off_t)pos,SEEK_SET) && fread(out,1,n,f)==n;
}
typedef struct { uint32_t compressed, size, crc, offset; uint16_t method, flags; char *name; } Entry;
static int directory(FILE *f, Entry **entries, size_t *count, uint64_t *cdstart, char *e, size_t en) {
    if (fseeko(f,0,SEEK_END)) return fail(e,en,"Cannot seek file");
    off_t end=ftello(f);
    if (end<22) return fail(e,en,"Not a ZIP archive");
    size_t tail=(size_t)(end>65557?65557:end);
    unsigned char *buf=malloc(tail);
    if (!buf) return fail(e,en,"Out of memory");
    if (!readat(f,(uint64_t)end-tail,buf,tail)) { free(buf); return fail(e,en,"Cannot read ZIP"); }
    long index=-1;
    for (long i=(long)tail-22;i>=0;--i)
        if (u32(buf+i)==0x06054b50 && (size_t)i+22+u16(buf+i+20)==tail) { index=i; break; }
    if(index<0) {free(buf);return fail(e,en,"ZIP end record missing");}
    unsigned char *p=buf+index;
    uint16_t n=u16(p+10); uint32_t bytes=u32(p+12), start=u32(p+16);
    uint64_t eocd=(uint64_t)end-tail+(uint64_t)index;
    int bad=u16(p+4)||u16(p+6)||u16(p+8)!=n||n==65535||bytes==0xffffffff||start==0xffffffff;
    free(buf);
    if(bad) return fail(e,en,"ZIP64 or multipart ZIP is not supported in v0.1");
    if (!n || n>50000 || (uint64_t)start+bytes!=eocd) return fail(e,en,"Invalid ZIP directory");
    Entry *list=calloc(n,sizeof(Entry)); if(!list)return fail(e,en,"Out of memory");
    uint64_t pos=start;
    for(size_t i=0;i<n;i++) {
        unsigned char h[46];
        if(pos+46>eocd||!readat(f,pos,h,46)||u32(h)!=0x02014b50) goto invalid;
        uint16_t nl=u16(h+28),extra=u16(h+30),comment=u16(h+32);
        if(!nl||nl>4096||pos+46+nl+extra+comment>eocd||u16(h+34))goto invalid;
        list[i].name=calloc((size_t)nl+1,1); if(!list[i].name)goto invalid;
        if(!readat(f,pos+46,list[i].name,nl)||memchr(list[i].name,0,nl))goto invalid;
        char *name=list[i].name;
        if(name[0]=='/'||strchr(name,'\\')||strstr(name,"../")||strstr(name,"/./"))goto invalid;
        list[i].flags=u16(h+8);list[i].method=u16(h+10);list[i].crc=u32(h+16);
        list[i].compressed=u32(h+20);list[i].size=u32(h+24);list[i].offset=u32(h+42);
        if(list[i].offset==0xffffffff||list[i].size==0xffffffff||list[i].compressed==0xffffffff)goto invalid;
        if((uint64_t)list[i].offset+30+list[i].compressed>start)goto invalid;
        pos+=46+nl+extra+comment;
    }
    if(pos!=eocd)goto invalid;
    *entries=list;*count=n;*cdstart=start;return 1;
invalid:
    for(size_t i=0;i<n;i++)free(list[i].name);
    free(list);return fail(e,en,"Invalid or unsupported ZIP directory");
}
static void freeentries(Entry *entries,size_t n){for(size_t i=0;i<n;i++)free(entries[i].name);free(entries);}
static int read_member(const char *wanted,const char *path,unsigned char **plist,size_t *length,char **bundle_root,char *error,size_t en){
    *plist=NULL;*length=0;*bundle_root=NULL;
    FILE *f=fopen(path,"rb");if(!f)return fail(error,en,"Cannot open downloaded file");
    Entry *entries=NULL;size_t n=0;uint64_t cd=0;int ok=0;unsigned char *packed=NULL,*out=NULL;
    if(!directory(f,&entries,&n,&cd,error,en))goto done;
    Entry *main=NULL;
    for(size_t i=0;i<n;i++){
        char *name=entries[i].name;
        if(wanted){
            if(!strcmp(name,wanted)){ if(main)goto done; main=&entries[i]; }
            continue;
        }
        if(strncmp(name,"Payload/",8))continue;
        char *slash=strchr(name+8,'/');
        if(!slash||slash-name<12||strncmp(slash-4,".app",4)||strcmp(slash,"/Info.plist"))continue;
        if(main){fail(error,en,"Multiple main apps in archive");goto done;}main=&entries[i];
    }
    if(!main){fail(error,en,"Payload/App.app/Info.plist is missing");goto done;}
    if(main->flags&1){fail(error,en,"Password-protected ZIP is not supported");goto done;}
    if(!main->size||main->size>4194304||main->compressed>4194304){fail(error,en,"Info.plist exceeds size limit");goto done;}
    unsigned char local[30];
    if(!readat(f,main->offset,local,30)||u32(local)!=0x04034b50||u16(local+8)!=main->method||u16(local+6)!=main->flags){fail(error,en,"Invalid ZIP local header");goto done;}
    uint16_t nl=u16(local+26);uint64_t dataoff=(uint64_t)main->offset+30+nl+u16(local+28);
    char name[4097];
    if(nl!=strlen(main->name)||nl>4096||!readat(f,main->offset+30,name,nl)||memcmp(name,main->name,nl)||dataoff+main->compressed>cd){fail(error,en,"ZIP entry mismatch");goto done;}
    packed=malloc(main->compressed?main->compressed:1);out=malloc(main->size);
    if(!packed||!out||!readat(f,dataoff,packed,main->compressed)){fail(error,en,"Cannot read Info.plist");goto done;}
    if(main->method==0){
        if(main->compressed!=main->size){fail(error,en,"Stored entry size mismatch");goto done;}
        memcpy(out,packed,main->size);
    }else if(main->method==8){
        z_stream s;memset(&s,0,sizeof(s));s.next_in=packed;s.avail_in=main->compressed;s.next_out=out;s.avail_out=main->size;
        if(inflateInit2(&s,-MAX_WBITS)!=Z_OK){fail(error,en,"Inflater unavailable");goto done;}
        int ret=inflate(&s,Z_FINISH);int valid=ret==Z_STREAM_END&&s.total_out==main->size&&s.total_in==main->compressed;
        inflateEnd(&s);if(!valid){fail(error,en,"Invalid compressed Info.plist");goto done;}
    }else{fail(error,en,"Unsupported ZIP compression");goto done;}
    if((uint32_t)crc32(0,out,main->size)!=main->crc){fail(error,en,"Info.plist checksum mismatch");goto done;}
    if(wanted){*plist=out;*length=main->size;out=NULL;ok=1;goto done;}
    size_t rootlen=strlen(main->name)-strlen("/Info.plist");
    *bundle_root=calloc(rootlen+1,1);if(!*bundle_root){fail(error,en,"Out of memory");goto done;}
    memcpy(*bundle_root,main->name,rootlen);*plist=out;*length=main->size;out=NULL;ok=1;
done:
    free(packed);free(out);freeentries(entries,n);fclose(f);return ok;
}
int vela_has_entry(const char *path,const char *name){
    FILE *f=fopen(path,"rb");if(!f)return 0;
    Entry *entries=NULL;size_t n=0;uint64_t cd=0;char error[128];int found=0;
    if(directory(f,&entries,&n,&cd,error,sizeof(error)))
        for(size_t i=0;i<n;i++)if(!strcmp(name,entries[i].name)&&entries[i].size>0)found++;
    freeentries(entries,n);fclose(f);return found==1;
}
void vela_free(void *value){free(value);}


int vela_read_ipa(const char *path,unsigned char **plist,size_t *length,char **root,char *error,size_t en){
    return read_member(NULL,path,plist,length,root,error,en);
}
int vela_icon(const char *path,const char *name,unsigned char **data,size_t *length){
    char *unused=NULL;char error[128];
    return read_member(name,path,data,length,&unused,error,sizeof(error));
}
