#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
// The game was seen to cut a path at 260 characters. A folder whose path is cut there is opened
// again in place of each of its subfolders, for ever, so a start with a deep add-on never ends.
// Inside another app's container (LiveContainer) the path to the game is already 178 long.
//
// Returns a shorter path to the same game folder, through a link in one of this process's
// temporary folders, or `directory` unchanged when it is short enough or no link could be made.
// `note` says which, for the log. No game file moves.
NSString *TKShortGameDirectory(NSString *directory, NSString *_Nullable *_Nullable note);
// The same, choosing among the given temporary folders. Separate so a test can name them.
NSString *TKShortGameDirectoryIn(NSString *directory, NSArray<NSString *> *temporaries,
                                 NSString *_Nullable *_Nullable note);
// Names the folder the guest is given in place of the plain one. Call before the guest starts, and
// only when the two differ: without it the guest's getcwd stays the system's own.
void TKPresentGameDirectory(NSString *shorter);
bool tk_game_folder_presented(void);
// getcwd, answering with the presented name for the presented folder and anything inside it.
// The kernel answers with the real path, from which the guest would build the long one again.
char *_Nullable tk_presented_getcwd(char *_Nullable buffer, size_t size);
NS_ASSUME_NONNULL_END
