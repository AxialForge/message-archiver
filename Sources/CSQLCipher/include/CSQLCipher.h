// Exposes SQLCipher (SQLite with encryption) to Swift.
// Never import Apple's SQLite3 module in the same file: the names collide.
#ifndef CSQLCIPHER_H
#define CSQLCIPHER_H
#ifndef SQLITE_HAS_CODEC
#define SQLITE_HAS_CODEC 1
#endif
#include "sqlcipher_sqlite3.h"
#endif
