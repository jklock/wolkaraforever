#include "AddonIndex.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <time.h>
#include <unistd.h>

// What ATTR_CMN_OBJTYPE answers; <sys/vnode.h> names them, and the iOS SDK leaves it out.
enum { VREG=1, VDIR=2, VLNK=5 };
#define THREADS 4
#define BUFFER (256*1024)
// The walks are seconds apart. A minute of silence means the start is over; five minutes is the
// most a list may be trusted for, whatever is still asking.
#define QUIET_SECONDS 60
#define LONGEST_SECONDS 300

struct addon_folder;
struct addon_entry {
    char *name;
    struct addon_folder *folder;       // a folder that was itself read
    struct timespec accessed, modified, changed, born;
    uint64_t file; off_t size; blkcnt_t blocks;
    dev_t device; uid_t owner; gid_t group; uint32_t flags; uint32_t links;
    mode_t mode;
    bool known;                  // false: a link or another kind; ask the system
};
struct addon_folder {
    struct addon_folder *next;         // in the hash chain, then in the list of work
    struct addon_folder *work;
    char *path;
    struct addon_entry *entries;       // in the order the system gave them
    uint32_t *sorted;            // the same, by name
    uint32_t count, space;
    uint64_t file, parent;
    bool complete;
};
#define BUCKETS 65536
static struct addon_folder **buckets;
static char *root; static size_t root_length;
static FILE *report;

static pthread_mutex_t work_lock=PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t work_ready=PTHREAD_COND_INITIALIZER;
static struct addon_folder *work; static long pending;

// 0 never started, 1 reading, 2 answering, 3 finished.
static _Atomic int state;
static pthread_mutex_t state_lock=PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t state_changed=PTHREAD_COND_INITIALIZER;
// Held for reading by every answer, so -stop cannot free a list that is being used.
static pthread_rwlock_t list_lock=PTHREAD_RWLOCK_INITIALIZER;
static _Atomic long open_handles;
static _Atomic uint64_t used_at, answered_stats, answered_folders, folders_read, files_read;
static uint64_t began;

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static uint32_t hash(const char *text, size_t length) {
    uint32_t h=2166136261u; for (size_t i=0;i<length;i++) h=(h^(unsigned char)text[i])*16777619u;
    return (h^(h>>16))%BUCKETS;
}

#pragma mark - Reading

static struct addon_folder *new_folder(const char *path) {
    struct addon_folder *folder=calloc(1,sizeof *folder);
    if (folder && !(folder->path=strdup(path))) { free(folder); folder=NULL; }
    return folder;
}
static void add_work(struct addon_folder *folder) {
    pthread_mutex_lock(&work_lock);
    folder->work=work; work=folder; pending++;
    uint32_t place=hash(folder->path,strlen(folder->path));
    folder->next=buckets[place]; buckets[place]=folder;
    pthread_cond_signal(&work_ready);
    pthread_mutex_unlock(&work_lock);
}
static int by_name(void *context, const void *a, const void *b) {
    const struct addon_entry *entries=context;
    return strcmp(entries[*(const uint32_t *)a].name,entries[*(const uint32_t *)b].name);
}
#define TAKE(value) do { memcpy(&(value),at,sizeof(value)); at+=sizeof(value); } while (0)
static bool add_entry(struct addon_folder *folder, char *at) {
    const attrgroup_t needed=ATTR_CMN_NAME|ATTR_CMN_DEVID|ATTR_CMN_OBJTYPE|ATTR_CMN_CRTIME|ATTR_CMN_MODTIME|
        ATTR_CMN_CHGTIME|ATTR_CMN_ACCTIME|ATTR_CMN_OWNERID|ATTR_CMN_GRPID|ATTR_CMN_ACCESSMASK|ATTR_CMN_FLAGS|ATTR_CMN_FILEID;
    attribute_set_t got; TAKE(got);
    if ((got.commonattr&needed)!=needed) return false;
    if (folder->count==folder->space) {
        uint32_t space=folder->space?folder->space*2:8;
        struct addon_entry *more=realloc(folder->entries,space*sizeof *more); if (!more) return false;
        folder->entries=more; folder->space=space;
    }
    struct addon_entry entry={0}; attrreference_t name; const char *text=at; fsobj_type_t type; uint32_t mode;
    TAKE(name); text+=name.attr_dataoffset;
    TAKE(entry.device); TAKE(type); TAKE(entry.born); TAKE(entry.modified); TAKE(entry.changed); TAKE(entry.accessed);
    TAKE(entry.owner); TAKE(entry.group); TAKE(mode); TAKE(entry.flags); TAKE(entry.file);
    off_t allocated=0; uint32_t children=0;
    if (type==VREG && (got.fileattr&(ATTR_FILE_LINKCOUNT|ATTR_FILE_ALLOCSIZE|ATTR_FILE_DATALENGTH))==
                      (ATTR_FILE_LINKCOUNT|ATTR_FILE_ALLOCSIZE|ATTR_FILE_DATALENGTH)) {
        TAKE(entry.links); TAKE(allocated); TAKE(entry.size);
        entry.mode=S_IFREG|(mode&07777); entry.known=true;
        atomic_fetch_add(&files_read,1);
    } else if (type==VDIR && (got.dirattr&(ATTR_DIR_ENTRYCOUNT|ATTR_DIR_ALLOCSIZE|ATTR_DIR_DATALENGTH))==
                             (ATTR_DIR_ENTRYCOUNT|ATTR_DIR_ALLOCSIZE|ATTR_DIR_DATALENGTH)) {
        TAKE(children); TAKE(allocated); TAKE(entry.size);
        entry.links=children+2; entry.mode=S_IFDIR|(mode&07777); entry.known=true;
    } else entry.mode=type==VDIR?S_IFDIR:type==VREG?S_IFREG:type==VLNK?S_IFLNK:0;
    entry.blocks=allocated/512;
    if (!(entry.name=strdup(text))) return false;
    if (type==VDIR) {
        char path[PATH_MAX];
        if (snprintf(path,sizeof path,"%s/%s",folder->path,text)<(int)sizeof path && (entry.folder=new_folder(path))) {
            entry.folder->file=entry.file; entry.folder->parent=folder->file;
            add_work(entry.folder);
        }
    }
    folder->entries[folder->count++]=entry;
    return true;
}
static void read_folder(struct addon_folder *folder, char *buffer) {
    struct attrlist wanted={.bitmapcount=ATTR_BIT_MAP_COUNT,
        .commonattr=ATTR_CMN_RETURNED_ATTRS|ATTR_CMN_NAME|ATTR_CMN_DEVID|ATTR_CMN_OBJTYPE|ATTR_CMN_CRTIME|ATTR_CMN_MODTIME|
            ATTR_CMN_CHGTIME|ATTR_CMN_ACCTIME|ATTR_CMN_OWNERID|ATTR_CMN_GRPID|ATTR_CMN_ACCESSMASK|ATTR_CMN_FLAGS|ATTR_CMN_FILEID,
        .dirattr=ATTR_DIR_ENTRYCOUNT|ATTR_DIR_ALLOCSIZE|ATTR_DIR_DATALENGTH,
        .fileattr=ATTR_FILE_LINKCOUNT|ATTR_FILE_ALLOCSIZE|ATTR_FILE_DATALENGTH};
    int fd=open(folder->path,O_RDONLY|O_DIRECTORY|O_CLOEXEC); if (fd<0) return;
    int count; bool whole=true;
    while ((count=getattrlistbulk(fd,&wanted,buffer,BUFFER,0))>0) {
        char *at=buffer;
        for (int i=0;i<count;i++) {
            uint32_t length; memcpy(&length,at,sizeof length);
            if (!add_entry(folder,at+sizeof length)) whole=false;
            at+=length;
        }
    }
    close(fd);
    if (count<0 || !whole) return;
    if (folder->count && !(folder->sorted=malloc(folder->count*sizeof *folder->sorted))) return;
    for (uint32_t i=0;i<folder->count;i++) folder->sorted[i]=i;
    if (folder->count) qsort_r(folder->sorted,folder->count,sizeof *folder->sorted,folder->entries,by_name);
    folder->complete=true;
    atomic_fetch_add(&folders_read,1);
}
static void *reader(void *unused) {
    (void)unused;
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
    char *buffer=malloc(BUFFER);
    pthread_mutex_lock(&work_lock);
    for (;;) {
        while (!work && pending) pthread_cond_wait(&work_ready,&work_lock);
        struct addon_folder *folder=work; if (!folder) break;
        work=folder->work;
        pthread_mutex_unlock(&work_lock);
        if (buffer) read_folder(folder,buffer);
        pthread_mutex_lock(&work_lock);
        if (!--pending) pthread_cond_broadcast(&work_ready);
    }
    pthread_mutex_unlock(&work_lock);
    free(buffer);
    return NULL;
}
static void set_state(int value) {
    pthread_mutex_lock(&state_lock); atomic_store(&state,value);
    pthread_cond_broadcast(&state_changed); pthread_mutex_unlock(&state_lock);
}
static void *keeper(void *unused) {
    (void)unused;
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
    struct stat info; struct addon_folder *first=NULL;
    if (!stat(root,&info) && S_ISDIR(info.st_mode) && (first=new_folder(root))) {
        first->file=info.st_ino;
        char above[PATH_MAX]; snprintf(above,sizeof above,"%s/..",root);
        first->parent=stat(above,&info)?first->file:info.st_ino;
        add_work(first);
        pthread_t threads[THREADS]; int started=0;
        while (started<THREADS-1 && !pthread_create(&threads[started],NULL,reader,NULL)) started++;
        reader(NULL);
        for (int i=0;i<started;i++) pthread_join(threads[i],NULL);
    }
    atomic_store(&used_at,now());
    if (report) { fprintf(report,"[addons] read %llu folders and %llu files in %.2f s\n",atomic_load(&folders_read),
        atomic_load(&files_read),(double)(now()-began)/1e9); fflush(report); }
    set_state(first?2:3);
    while (atomic_load(&state)==2) {
        sleep(2);
        uint64_t time=now();
        if (time-atomic_load(&used_at)>QUIET_SECONDS*1000000000ull || time-began>LONGEST_SECONDS*1000000000ull)
            tk_addon_index_stop();
    }
    return NULL;
}
void tk_addon_index_start(const char *folder, FILE *log) {
    int never=0;
    if (!folder || !*folder || !atomic_compare_exchange_strong(&state,&never,1)) return;
    began=now(); report=log; root=strdup(folder); buckets=calloc(BUCKETS,sizeof *buckets);
    if (root) { root_length=strlen(root); while (root_length>1 && root[root_length-1]=='/') root[--root_length]=0; }
    pthread_t thread;
    if (!root || !buckets || pthread_create(&thread,NULL,keeper,NULL)) { set_state(3); return; }
    pthread_detach(thread);
}
void tk_addon_index_stop(void) {
    pthread_rwlock_wrlock(&list_lock);
    if (atomic_load(&state)==2 && !atomic_load(&open_handles)) {
        set_state(3);
        if (report) { fprintf(report,"[addons] start is over: %llu file checks and %llu folders were answered from the list, the last after %.1f s\n",
            atomic_load(&answered_stats),atomic_load(&answered_folders),(double)(atomic_load(&used_at)-began)/1e9); fflush(report); }
        for (int i=0;i<BUCKETS;i++) for (struct addon_folder *folder=buckets[i],*next; folder; folder=next) {
            next=folder->next;
            for (uint32_t j=0;j<folder->count;j++) free(folder->entries[j].name);
            free(folder->entries); free(folder->sorted); free(folder->path); free(folder);
        }
        free(buckets); buckets=NULL;
    }
    pthread_rwlock_unlock(&list_lock);
}

#pragma mark - Answering

// The path's length without a trailing slash when it is one this list could hold, or 0.
static size_t ours(const char *path) {
    int current=atomic_load(&state);
    if (!path || current==0 || current==3 || strncmp(path,root,root_length)) return 0;
    if (path[root_length] && path[root_length]!='/') return 0;
    size_t length=strlen(path);
    if (length>root_length && path[length-1]=='/') length--;
    if (length>=PATH_MAX) return 0;
    // Only the plain spelling of a path: no empty, "." or ".." parts to work out.
    for (size_t i=root_length;i<length;i++)
        if (path[i]=='/' && (path[i+1]=='/' || (path[i+1]=='.' && (i+2>=length || path[i+2]=='/' ||
            (path[i+2]=='.' && (i+3>=length || path[i+3]=='/')))))) return 0;
    if (current==1) {
        pthread_mutex_lock(&state_lock);
        while (atomic_load(&state)==1) pthread_cond_wait(&state_changed,&state_lock);
        pthread_mutex_unlock(&state_lock);
    }
    return length;
}
static struct addon_folder *find_folder(const char *path, size_t length) {
    for (struct addon_folder *folder=buckets[hash(path,length)]; folder; folder=folder->next)
        if (!strncmp(folder->path,path,length) && !folder->path[length]) return folder->complete?folder:NULL;
    return NULL;
}
int tk_addon_stat(const char *path, struct stat *buffer) {
    size_t length=ours(path);
    if (length<=root_length || !buffer) return stat(path,buffer);
    bool answered=false;
    pthread_rwlock_rdlock(&list_lock);
    if (atomic_load(&state)==2) {
        size_t cut=length; while (path[cut-1]!='/') cut--;
        struct addon_folder *folder=find_folder(path,cut-1);
        const char *name=path+cut; size_t size=length-cut;
        uint32_t low=0, high=folder?folder->count:0;
        while (low<high) {
            uint32_t middle=low+(high-low)/2; struct addon_entry *entry=&folder->entries[folder->sorted[middle]];
            int order=strncmp(name,entry->name,size); if (!order && entry->name[size]) order=-1;
            if (order<0) high=middle; else if (order>0) low=middle+1;
            else {
                // "file/" is an error the system words itself.
                if (!entry->known || (path[length]=='/' && !S_ISDIR(entry->mode))) break;
                memset(buffer,0,sizeof *buffer);
                buffer->st_dev=entry->device; buffer->st_mode=entry->mode; buffer->st_nlink=(nlink_t)entry->links;
                buffer->st_ino=entry->file; buffer->st_uid=entry->owner; buffer->st_gid=entry->group;
                buffer->st_atimespec=entry->accessed; buffer->st_mtimespec=entry->modified;
                buffer->st_ctimespec=entry->changed; buffer->st_birthtimespec=entry->born;
                buffer->st_size=entry->size; buffer->st_blocks=entry->blocks; buffer->st_blksize=4096;
                buffer->st_flags=entry->flags;
                answered=true; break;
            }
        }
    }
    pthread_rwlock_unlock(&list_lock);
    if (!answered) return stat(path,buffer);
    atomic_store(&used_at,now()); atomic_fetch_add(&answered_stats,1);
    return 0;
}

// Handles of ours, told apart from the system's by address: they all live in this table.
struct addon_handle { _Atomic bool taken; struct addon_folder *folder; long place; int fd; struct dirent entry; };
#define HANDLES 64
static struct addon_handle handles[HANDLES];
static struct addon_handle *mine(DIR *directory) {
    struct addon_handle *handle=(struct addon_handle *)directory;
    return handle>=handles && handle<handles+HANDLES?handle:NULL;
}
DIR *tk_addon_opendir(const char *path) {
    size_t length=ours(path);
    if (!length) return opendir(path);
    struct addon_handle *handle=NULL;
    pthread_rwlock_rdlock(&list_lock);
    struct addon_folder *folder=atomic_load(&state)==2?find_folder(path,length):NULL;
    for (int i=0; folder && i<HANDLES; i++) {
        bool taken=false;
        if (!atomic_compare_exchange_strong(&handles[i].taken,&taken,true)) continue;
        handle=&handles[i]; handle->folder=folder; handle->place=0; handle->fd=-1;
        atomic_fetch_add(&open_handles,1);
        break;
    }
    pthread_rwlock_unlock(&list_lock);
    if (!handle) return opendir(path);
    atomic_store(&used_at,now()); atomic_fetch_add(&answered_folders,1);
    return (DIR *)handle;
}
struct dirent *tk_addon_readdir(DIR *directory) {
    struct addon_handle *handle=mine(directory); if (!handle) return readdir(directory);
    struct addon_folder *folder=handle->folder;
    if (handle->place>=(long)folder->count+2) return NULL;
    struct dirent *entry=&handle->entry; const char *name; mode_t mode=S_IFDIR;
    if (handle->place==0) { name="."; entry->d_ino=folder->file; }
    else if (handle->place==1) { name=".."; entry->d_ino=folder->parent; }
    else {
        struct addon_entry *found=&folder->entries[handle->place-2];
        name=found->name; entry->d_ino=found->file; mode=found->mode;
    }
    size_t length=strlen(name); if (length>=sizeof entry->d_name) length=sizeof entry->d_name-1;
    memcpy(entry->d_name,name,length); entry->d_name[length]=0;
    entry->d_namlen=(uint16_t)length; entry->d_type=mode?IFTODT(mode):DT_UNKNOWN;
    entry->d_reclen=(uint16_t)((offsetof(struct dirent,d_name)+length+1+7)&~7ul);
    entry->d_seekoff=(uint64_t)++handle->place;
    return entry;
}
int tk_addon_closedir(DIR *directory) {
    struct addon_handle *handle=mine(directory); if (!handle) return closedir(directory);
    if (handle->fd>=0) close(handle->fd);
    handle->folder=NULL; atomic_store(&handle->taken,false); atomic_fetch_sub(&open_handles,1);
    return 0;
}
void tk_addon_rewinddir(DIR *directory) {
    struct addon_handle *handle=mine(directory); if (handle) handle->place=0; else rewinddir(directory);
}
long tk_addon_telldir(DIR *directory) {
    struct addon_handle *handle=mine(directory); return handle?handle->place:telldir(directory);
}
void tk_addon_seekdir(DIR *directory, long place) {
    struct addon_handle *handle=mine(directory);
    if (!handle) seekdir(directory,place); else if (place>=0) handle->place=place;
}
int tk_addon_dirfd(DIR *directory) {
    struct addon_handle *handle=mine(directory); if (!handle) return dirfd(directory);
    if (handle->fd<0) handle->fd=open(handle->folder->path,O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    return handle->fd;
}
