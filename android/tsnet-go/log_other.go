//go:build !android

package tsnetgo

import (
	"fmt"
	"os"
)

// logf 非 Android 兜底：写 stderr，保证 host 端 go vet/build 不破。
func logf(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "[tsnetgo] "+format+"\n", args...)
}
