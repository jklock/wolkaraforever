// The game's file locks, let go while the app is in the background.
//
// iOS ends an app (0xdead10cc) that is suspended while it holds a lock on a file outside its own
// container, and inside LiveContainer the game's folder is one. No other process uses the folder,
// so the locks are released on the way to the background and taken again on the way back.
#ifndef TK_BACKGROUND_LOCKS_H
#define TK_BACKGROUND_LOCKS_H
int tk_held_flock(int file, int operation);
int tk_held_fcntl(int file, int command, ...);
// Both report the number of locks, and are safe to call twice.
int tk_locks_let_go(void);
int tk_locks_take_back(void);
#endif
