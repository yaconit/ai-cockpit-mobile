//go:build android

package tsnetgo

/*
#cgo LDFLAGS: -llog
#include <android/log.h>
#include <stdlib.h>

static void tslog(const char* tag, const char* msg) {
    __android_log_print(ANDROID_LOG_INFO, tag, "%s", msg);
}
*/
import "C"

import (
	"fmt"
	"unsafe"
)

// logf 把 tsnet 内部日志经 cgo 写进 Android logcat（tag=tsnetgo）。
// cgo 不能直接调 variadic 的 __android_log_print，故经 C 侧 static 包装 tslog。
func logf(format string, args ...any) {
	msg := C.CString(fmt.Sprintf(format, args...))
	tag := C.CString("tsnetgo")
	C.tslog(tag, msg)
	C.free(unsafe.Pointer(msg))
	C.free(unsafe.Pointer(tag))
}
