// The shorter path to a deep game folder, on a real file system. Argument: an empty folder.
#import "ShortGamePath.h"
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;
static void check(BOOL ok, const char *what) { printf("%s %s\n", ok ? "PASS" : "FAIL", what); failures += !ok; }

int main(int count, char **arguments) { @autoreleasepool {
    if (count != 2) return 2;
    char real[PATH_MAX]; if (!realpath(arguments[1], real)) return 2;
    NSString *base = @(real), *note = nil;
    NSFileManager *files = NSFileManager.defaultManager;
    // An ordinary install: same path, nothing made, the system's own getcwd.
    NSString *ordinary = @"/var/mobile/Containers/Data/Application/00000000-0000-0000-0000-000000000000/Documents/World of Warcraft/_forever_";
    check(ordinary.length == 114 && TKShortGameDirectory(ordinary, &note) == ordinary, "an ordinary install keeps its path");
    check(!tk_game_folder_presented(), "and nothing is presented");

    NSString *container = @"/00000000-0000-0000-0000-000000000000/Documents/Data/Application/00000000-0000-0000-0000-000000000000/Documents";
    NSString *deep = [base stringByAppendingFormat:@"%@/World of Warcraft/_forever_", container];
    NSString *locked = [base stringByAppendingString:@"/locked"], *good = [base stringByAppendingString:@"/tmp"];
    NSString *link = [good stringByAppendingString:@"/wow"];
    for (NSString *folder in @[[deep stringByAppendingString:@"/Interface"], locked, good])
        [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    chmod(locked.fileSystemRepresentation, 0500);
    check([TKShortGameDirectoryIn(deep, @[locked], &note) isEqual:deep], "no writable folder: the plain path");
    check([TKShortGameDirectoryIn(deep, @[], &note) isEqual:deep], "no folder at all: the plain path");
    NSString *shorter = TKShortGameDirectoryIn(deep, @[locked, good], &note);
    check([shorter isEqual:[link stringByAppendingString:@"/_forever_"]], "the next writable folder is used");
    check([TKShortGameDirectoryIn(deep, @[good], &note) isEqual:shorter] && [note isEqual:@"existing link"], "a second start uses the same link");
    unlink(link.fileSystemRepresentation); symlink("/nowhere", link.fileSystemRepresentation);
    check([TKShortGameDirectoryIn(deep, @[good], &note) isEqual:shorter], "a stale link is replaced");

    // getcwd
    char plain[PATH_MAX], answer[PATH_MAX];
    chdir(shorter.fileSystemRepresentation); getcwd(plain, sizeof plain);
    check(tk_presented_getcwd(answer, sizeof answer) == answer && !strcmp(answer, plain), "getcwd before presenting is the system's");
    TKPresentGameDirectory(shorter);
    check(tk_game_folder_presented(), "the folder is presented");
    check(tk_presented_getcwd(answer, sizeof answer) == answer && [@(answer) isEqual:shorter], "getcwd in the game folder");
    chdir(deep.fileSystemRepresentation);
    check(tk_presented_getcwd(answer, sizeof answer) == answer && [@(answer) isEqual:shorter], "getcwd in the game folder entered by its plain path");
    errno = 0; check(!tk_presented_getcwd(answer, shorter.length) && errno == ERANGE, "getcwd with too little room");
    check(tk_presented_getcwd(answer, shorter.length + 1) == answer, "getcwd with just enough room");
    errno = 0; check(!tk_presented_getcwd(answer, 0) && errno == EINVAL, "getcwd with no room");
    char *made = tk_presented_getcwd(NULL, 0); check(made && [@(made) isEqual:shorter], "getcwd making its own buffer"); free(made);
    chdir("Interface");
    check(tk_presented_getcwd(answer, sizeof answer) && [@(answer) isEqual:[shorter stringByAppendingString:@"/Interface"]], "getcwd in a folder inside it");
    NSString *beside = [deep stringByAppendingString:@"beside"];
    [files createDirectoryAtPath:beside withIntermediateDirectories:YES attributes:nil error:NULL];
    chdir(beside.fileSystemRepresentation);
    check(tk_presented_getcwd(answer, sizeof answer) && [@(answer) isEqual:beside], "getcwd in a folder whose name only starts the same");
    chdir("/"); check(tk_presented_getcwd(answer, sizeof answer) && !strcmp(answer, "/"), "getcwd elsewhere");

    unlink(link.fileSystemRepresentation);
    NSString *kept = [link stringByAppendingString:@"/keep"];
    [files createDirectoryAtPath:kept withIntermediateDirectories:YES attributes:nil error:NULL];
    check([TKShortGameDirectoryIn(deep, @[good], &note) isEqual:deep] && [files fileExistsAtPath:kept], "a real folder of that name is left alone");
    chmod(locked.fileSystemRepresentation, 0700);
    return failures != 0;
} }
