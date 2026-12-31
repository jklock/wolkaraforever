// Every answer the add-on index gives, beside the system's own answer to the same question.
//
//   test_addon_index <empty folder>            build a small tree there and check everything
//   test_addon_index --compare <add-on folder> compare a real add-on folder, changing nothing
#include "AddonIndex.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static _Atomic long wrong; static long folders, files;
static void fail(const char *what, const char *path) { if (wrong++<10) fprintf(stderr,"%s: %s\n",what,path); }
static double seconds(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1e9; }

static void same_stat(const char *path) {
    struct stat a, b; memset(&a,0,sizeof a); memset(&b,0,sizeof b);
    errno=0; int x=stat(path,&a), xe=errno; errno=0; int y=tk_addon_stat(path,&b), ye=errno;
    if (x!=y || (x && xe!=ye)) { fail("result",path); return; }
    if (x) return;
#define SAME(field) if (a.field!=b.field) fail(#field,path)
    SAME(st_dev); SAME(st_mode); SAME(st_nlink); SAME(st_ino); SAME(st_uid); SAME(st_gid); SAME(st_rdev);
    SAME(st_size); SAME(st_blocks); SAME(st_blksize); SAME(st_flags);
    SAME(st_mtimespec.tv_sec); SAME(st_mtimespec.tv_nsec); SAME(st_ctimespec.tv_sec); SAME(st_ctimespec.tv_nsec);
    SAME(st_birthtimespec.tv_sec); SAME(st_birthtimespec.tv_nsec);
}
static void same_tree(const char *path) {
    DIR *a=opendir(path), *b=tk_addon_opendir(path); folders++;
    if (!a || !b) { if (a || b) fail("opendir",path); if (a) closedir(a); if (b) tk_addon_closedir(b); return; }
    for (;;) {
        struct dirent *x=readdir(a), *y=tk_addon_readdir(b);
        if (!x || !y) { if (x || y) fail("number of entries",path); break; }
        if (strcmp(x->d_name,y->d_name) || x->d_namlen!=y->d_namlen || x->d_type!=y->d_type || x->d_ino!=y->d_ino) fail("entry",path);
        if (!strcmp(x->d_name,".") || !strcmp(x->d_name,"..")) continue;
        char child[PATH_MAX]; snprintf(child,sizeof child,"%s/%s",path,x->d_name);
        same_stat(child);
        if (x->d_type==DT_DIR) same_tree(child); else files++;
    }
    closedir(a); tk_addon_closedir(b);
}
static void walk(const char *path) {
    DIR *folder=tk_addon_opendir(path); if (!folder) return;
    struct dirent *entry; struct stat info; char child[PATH_MAX];
    while ((entry=tk_addon_readdir(folder))) {
        if (!strcmp(entry->d_name,".") || !strcmp(entry->d_name,"..")) continue;
        snprintf(child,sizeof child,"%s/%s",path,entry->d_name);
        if (!tk_addon_stat(child,&info) && S_ISDIR(info.st_mode)) walk(child);
    }
    tk_addon_closedir(folder);
}
static void *walker(void *path) { for (int i=0;i<20;i++) walk(path); return NULL; }

static void make(const char *root, const char *name, const char *text) {
    char path[PATH_MAX]; snprintf(path,sizeof path,"%s/%s",root,name);
    if (!text) { if (mkdir(path,0755)) { perror(path); exit(2); } return; }
    FILE *file=fopen(path,"w"); if (!file) { perror(path); exit(2); } fputs(text,file); fclose(file);
}
static void small(const char *root) {
    make(root,"Voice",NULL); make(root,"Voice/Voice.toc","## Title: Voice\n"); make(root,"Voice/empty",NULL);
    make(root,"Voice/sounds",NULL); make(root,"Voice/caf\xc3\xa9.lua",""); make(root,"loose",""); make(root,".hidden","x");
    for (int i=0;i<600;i++) { char name[64]; snprintf(name,sizeof name,"Voice/sounds/%d-accept",i); make(root,name,NULL); strlcat(name,"/a.ogg",sizeof name); make(root,name,"sound"); }
    char path[PATH_MAX];
    snprintf(path,sizeof path,"%s/link",root); symlink("Voice/Voice.toc",path);
    snprintf(path,sizeof path,"%s/linkdir",root); symlink("Voice",path);
    snprintf(path,sizeof path,"%s/dead",root); symlink("nowhere",path);
    snprintf(path,sizeof path,"%s/Voice/hard.toc",root); char from[PATH_MAX]; snprintf(from,sizeof from,"%s/Voice/Voice.toc",root); link(from,path);
}
int main(int count, char **arguments) {
    bool compare=count==3 && !strcmp(arguments[1],"--compare");
    if (count!=2 && !compare) { fprintf(stderr,"usage: test_addon_index [--compare] <folder>\n"); return 2; }
    char root[PATH_MAX]; if (!realpath(arguments[count-1],root)) { perror(arguments[count-1]); return 2; }
    if (!compare) small(root);
    // Before it is started every call is the system's.
    same_stat(root);
    double start=seconds(); tk_addon_index_start(root,stderr); walk(root); double first=seconds()-start;
    start=seconds(); walk(root); printf("walks: %.2f s with the reading, then %.2f s\n",first,seconds()-start);
    same_tree(root);
    if (!compare) {
        // Paths the list must hand to the system, or refuse exactly as the system does.
        const char *odd[]={"","/","/nothing","/nothing/below","//loose","/./loose","/../x","/Voice/../loose","/Voice/.","/Voice/..",
            "/link","/link/","/linkdir","/linkdir/","/linkdir/Voice.toc","/dead","/loose/","/loose/below","/Voice/","/voice","/Voic","/Voice/sound"};
        char path[PATH_MAX];
        for (size_t i=0;i<sizeof odd/sizeof *odd;i++) { snprintf(path,sizeof path,"%s%s",root,odd[i]); same_stat(path); }
        snprintf(path,sizeof path,"%s-beside",root); same_stat(path); same_stat(""); same_stat("/");
        errno=0; snprintf(path,sizeof path,"%s/loose",root); if (tk_addon_opendir(path) || errno!=ENOTDIR) fail("opendir on a file",path);
        errno=0; snprintf(path,sizeof path,"%s/nothing",root); if (tk_addon_opendir(path) || errno!=ENOENT) fail("opendir on nothing",path);
        // A folder reached through a link is the system's; so is every folder outside.
        snprintf(path,sizeof path,"%s/linkdir",root); same_tree(path);

        // Places, and the descriptor behind a handle.
        DIR *folder=tk_addon_opendir(root); struct stat a, b; char name[NAME_MAX+1];
        tk_addon_readdir(folder); long place=tk_addon_telldir(folder);
        strlcpy(name,tk_addon_readdir(folder)->d_name,sizeof name); tk_addon_seekdir(folder,place);
        if (strcmp(name,tk_addon_readdir(folder)->d_name)) fail("seekdir",root);
        tk_addon_rewinddir(folder); if (strcmp(tk_addon_readdir(folder)->d_name,".")) fail("rewinddir",root);
        if (stat(root,&a) || fstat(tk_addon_dirfd(folder),&b) || a.st_ino!=b.st_ino) fail("dirfd",root);
        // The list outlives a handle that is still open.
        tk_addon_index_stop(); if (!tk_addon_readdir(folder)) fail("stopped under an open folder",root);
        tk_addon_closedir(folder);

        // More folders open at once than there are handles: the rest are the system's.
        DIR *many[100]; for (int i=0;i<100;i++) if (!(many[i]=tk_addon_opendir(root)) || !tk_addon_readdir(many[i])) fail("many folders open",root);
        for (int i=0;i<100;i++) tk_addon_closedir(many[i]);
    }
    pthread_t threads[4]; for (int i=0;i<4;i++) pthread_create(&threads[i],NULL,walker,root);
    usleep(5000); tk_addon_index_stop();
    for (int i=0;i<4;i++) pthread_join(threads[i],NULL);
    tk_addon_index_stop();
    if (!compare) {
        // Over: what is made now is seen.
        make(root,"later","x"); char path[PATH_MAX]; snprintf(path,sizeof path,"%s/later",root);
        struct stat info; if (tk_addon_stat(path,&info)) fail("a file made after the list was dropped",path);
        same_tree(root);
    }
    printf("compared %ld folders and %ld files: %ld differences\n",folders,files,atomic_load(&wrong));
    return wrong!=0;
}
