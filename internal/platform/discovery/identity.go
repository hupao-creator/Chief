package discovery

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
)

// Identity binds in-memory facts to the native environment and file generation.
// No environment values, credentials or file contents are stored in the key or
// logged. Callers list their own native configuration files; discovery does not
// interpret another engine's account format. TTL/manual refresh still covers
// changes not observable through files, such as keychain and remote accounts.
func Identity(environment map[string]string, paths ...string) string {
	hash := sha256.New()
	encoder := json.NewEncoder(hash)
	_ = encoder.Encode(environment)
	for _, path := range paths {
		_ = encoder.Encode(path)
		if canonical, err := filepath.EvalSymlinks(path); err == nil {
			_ = encoder.Encode(canonical)
		}
		if info, err := os.Stat(path); err == nil {
			_ = encoder.Encode(fileGeneration(info))
		} else {
			_ = encoder.Encode("unavailable")
		}
	}
	return hex.EncodeToString(hash.Sum(nil))
}

// RoleNamespace persists only a digest of the adapter's effective native
// route. The broader inputs that invalidate a discovery read stay in memory.
func RoleNamespace(storage, executable string, binding any) (string, error) {
	value, err := json.Marshal([]any{RolePath(storage), RolePath(executable), binding})
	if err != nil {
		return "", err
	}
	hash := sha256.Sum256(value)
	return "role-v2:" + hex.EncodeToString(hash[:]), nil
}

func RolePath(path string) string {
	if path == "" || path == ":memory:" {
		return path
	}
	if absolute, err := filepath.Abs(path); err == nil {
		path = absolute
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err == nil {
		return resolved
	}
	// Native storage may be allocated on the first turn. Resolve its existing
	// parent so creating the directory cannot change its recorded identity.
	parent := filepath.Dir(path)
	if errors.Is(err, os.ErrNotExist) && parent != path {
		return filepath.Join(RolePath(parent), filepath.Base(path))
	}
	return filepath.Clean(path)
}

// Include file replacement/change identity without atime: executing a binary or
// reading a configuration must not invalidate its own cache. Field selection
// keeps the fingerprint portable across native stat representations.
func fileGeneration(info os.FileInfo) []any {
	generation := []any{info.Size(), info.ModTime().UnixNano(), info.Mode()}
	value := reflect.ValueOf(info.Sys())
	if value.IsValid() && value.Kind() == reflect.Pointer && !value.IsNil() {
		value = value.Elem()
	}
	if value.IsValid() && value.Kind() == reflect.Struct {
		for _, name := range []string{"Dev", "Ino", "Ctimespec", "Ctim", "Ctime", "CtimeNsec", "CreationTime"} {
			field := value.FieldByName(name)
			if field.IsValid() && field.CanInterface() {
				generation = append(generation, name, field.Interface())
			}
		}
	}
	return generation
}
