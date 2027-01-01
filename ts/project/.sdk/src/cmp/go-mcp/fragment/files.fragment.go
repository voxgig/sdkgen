package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	sdk "GOMODULE"
	"GOMODULE/feature/binary"
	"GOMODULE/utility/codec"
)

// What a slot of an entity moves: read is a download, write an upload. The args go in the
// body of the operation that hands out the slot's link.
type fileSlot struct {
	read      bool
	write     bool
	readArgs  []string
	writeArgs []string
}

// The options of a call on the slot, with the args that the record gives, which leave it.
func (s fileSlot) options(record map[string]any, write bool) map[string]any {
	names, args := s.readArgs, map[string]any{}
	if write {
		names = s.writeArgs
	}
	for _, name := range names {
		if val, ok := record[name]; ok {
			args[name] = val
			delete(record, name)
		}
	}
	if 0 == len(args) {
		return map[string]any{}
	}
	return map[string]any{"args": args}
}

// The slots of each entity, by the action that names them; "" is the
// entity's own.
var fileSlots = map[string]map[string]fileSlot{
	// <[SLOT:fileSlots]>
}

const sandboxText = "Paths are relative to the server's file root (its -files-root flag); " +
	"absolute paths, '..' and links that lead out of it are refused, and no tool lists it."

// <[SLOT:fileArgs]>

type fileHandle interface {
	Save(gctx context.Context, path string, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	SaveInto(gctx context.Context, dir string, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	Put(gctx context.Context, source any, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	Info() (map[string]any, error)
}

// The directory an agent's paths are confined to. os.Root resolves a path
// the way the kernel would and refuses one whose links lead out of it.
type fileRoot struct {
	dir  string
	root *os.Root
}

var errOutside = errors.New("path must be relative to the file root, and stay inside it")
var errLeadsOut = errors.New("path leads out of the file root")

func openFileRoot(dir string) (*fileRoot, error) {
	abs, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	real, err := filepath.EvalSymlinks(abs)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(real)
	if err != nil {
		return nil, err
	}
	return &fileRoot{dir: real, root: root}, nil
}

func local(rel string) (string, error) {
	if "" == rel {
		rel = "."
	}
	if !filepath.IsLocal(rel) {
		return "", errOutside
	}
	return filepath.Clean(rel), nil
}

func (r *fileRoot) stat(rel string, follow bool) (fs.FileInfo, error) {
	var info fs.FileInfo
	var err error
	if follow {
		info, err = r.root.Stat(rel)
	} else {
		info, err = r.root.Lstat(rel)
	}
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, errLeadsOut
	}
	return info, err
}

// A file to write: its directory inside the root, and its name not a link.
func (r *fileRoot) target(rel string) (string, string, error) {
	clean, err := local(rel)
	if err != nil {
		return "", "", err
	}
	if "." == clean {
		return "", "", errors.New("path names the file to write")
	}
	dir, err := r.stat(filepath.Dir(clean), true)
	if err != nil || !dir.IsDir() {
		if errors.Is(err, errLeadsOut) {
			return "", "", err
		}
		return "", "", errors.New("the directory of path does not exist under the file root")
	}
	if info, err := r.stat(clean, false); err == nil && 0 != info.Mode()&fs.ModeSymlink {
		return "", "", errors.New("path is a link, and the file tools write through none")
	} else if errors.Is(err, errLeadsOut) {
		return "", "", err
	}
	return filepath.Join(r.dir, clean), clean, nil
}

// A directory to save into, inside the root.
func (r *fileRoot) directory(rel string) (string, string, error) {
	clean, err := local(rel)
	if err != nil {
		return "", "", err
	}
	info, err := r.stat(clean, true)
	if err != nil || !info.IsDir() {
		if errors.Is(err, errLeadsOut) {
			return "", "", err
		}
		return "", "", errors.New("dir is not a directory under the file root")
	}
	return filepath.Join(r.dir, clean), clean, nil
}

// A file to send, inside the root once its links are followed.
func (r *fileRoot) source(rel string) (string, string, error) {
	clean, err := local(rel)
	if err != nil {
		return "", "", err
	}
	info, err := r.stat(clean, true)
	if err != nil || !info.Mode().IsRegular() {
		if errors.Is(err, errLeadsOut) {
			return "", "", err
		}
		return "", "", errors.New("path is not a file under the file root")
	}
	return filepath.Join(r.dir, clean), clean, nil
}

func slotText(slot string) string {
	if "" == slot {
		return "its own"
	}
	return fmt.Sprintf("%q", slot)
}

// The slot asked for, if the entity has it and moves it this way.
func fileSlotFor(entity string, slot string, write bool) (fileSlot, error) {
	slots, ok := fileSlots[strings.ToLower(entity)]
	if !ok {
		return fileSlot{}, fmt.Errorf("%s has no file slot", entity)
	}
	def, ok := slots[slot]
	if !ok {
		names := []string{}
		for s := range slots {
			names = append(names, slotText(s))
		}
		sort.Strings(names)
		return def, fmt.Errorf("%s has no slot %s (its slots: %s)", entity, slotText(slot), strings.Join(names, ", "))
	}
	if write && !def.write {
		return def, fmt.Errorf("%s's slot %s is not written by the API", entity, slotText(slot))
	}
	if !write && !def.read {
		return def, fmt.Errorf("%s's slot %s is not read from the API", entity, slotText(slot))
	}
	return def, nil
}

// registerFileTools adds the file tools when a root is given, and nothing
// otherwise. They run on a client of their own, built on first use with the
// binary feature active.
func registerFileTools(server *mcp.Server, opts map[string]any, dir string) error {
	if "" == dir {
		return nil
	}
	root, err := openFileRoot(dir)
	if err != nil {
		return fmt.Errorf("-files-root: %w", err)
	}
	var client *sdk.ProjectNameSDK
	var made error
	files := func() (*sdk.ProjectNameSDK, error) {
		if nil == client && nil == made {
			fopts := map[string]any{}
			for k, v := range opts {
				fopts[k] = v
			}
			// #BinaryOn
			client, made = sdk.NewProjectNameSDK(fopts)
		}
		return client, made
	}
	// <[SLOT:fileRegistrations]>
	return nil
}

func saveFile(ctx context.Context, files func() (*sdk.ProjectNameSDK, error), root *fileRoot,
	args SaveFileArgs) (*mcp.CallToolResult, any, error) {
	def, err := fileSlotFor(args.Entity, args.Slot, false)
	if err != nil {
		return opError(err)
	}
	path, rel, err := root.target(args.Path)
	if err != nil {
		return opError(err)
	}
	client, err := files()
	if err != nil {
		return opError(err)
	}
	opts := def.options(args.Query, false)
	handle := fileHandleFor(client, args.Entity, args.Slot, args.Query)
	if nil == handle {
		return toolError(args.Entity + " has no file slot")
	}
	opts["overwrite"] = args.Overwrite
	if _, err := handle.Save(ctx, path, opts, nil); err != nil {
		return opError(err)
	}
	info, err := handle.Info()
	if err != nil {
		return opError(err)
	}
	return describeFile(info, rel)
}

func saveFileInto(ctx context.Context, files func() (*sdk.ProjectNameSDK, error), root *fileRoot,
	args SaveFileIntoArgs) (*mcp.CallToolResult, any, error) {
	def, err := fileSlotFor(args.Entity, args.Slot, false)
	if err != nil {
		return opError(err)
	}
	dir, rel, err := root.directory(args.Dir)
	if err != nil {
		return opError(err)
	}
	client, err := files()
	if err != nil {
		return opError(err)
	}
	opts := def.options(args.Query, false)
	handle := fileHandleFor(client, args.Entity, args.Slot, args.Query)
	if nil == handle {
		return toolError(args.Entity + " has no file slot")
	}
	opts["overwrite"] = args.Overwrite
	if "" != args.Name {
		opts["name"] = args.Name
	}
	if _, err := handle.SaveInto(ctx, dir, opts, nil); err != nil {
		return opError(err)
	}
	info, err := handle.Info()
	if err != nil {
		return opError(err)
	}
	chosen, _ := info["name"].(string)
	if "" == chosen {
		chosen = binary.SafeName(args.Name)
	}
	return describeFile(info, filepath.Join(rel, chosen))
}

func putFile(ctx context.Context, files func() (*sdk.ProjectNameSDK, error), root *fileRoot,
	args PutFileArgs) (*mcp.CallToolResult, any, error) {
	def, err := fileSlotFor(args.Entity, args.Slot, true)
	if err != nil {
		return opError(err)
	}
	path, rel, err := root.source(args.Path)
	if err != nil {
		return opError(err)
	}
	client, err := files()
	if err != nil {
		return opError(err)
	}
	opts := def.options(args.Query, true)
	handle := fileHandleFor(client, args.Entity, args.Slot, args.Query)
	if nil == handle {
		return toolError(args.Entity + " has no file slot")
	}
	source, err := client.Binary.Path(path, nil)
	if err != nil {
		return opError(err)
	}
	if "" != args.IfMatch {
		opts["ifMatch"] = args.IfMatch
	}
	if _, err := handle.Put(ctx, source, opts, nil); err != nil {
		return opError(err)
	}
	info, err := handle.Info()
	if err != nil {
		return opError(err)
	}
	return describeFile(info, rel)
}

// What a completed transfer is reported as, its path under the root: never
// its bytes.
func describeFile(info map[string]any, rel string) (*mcp.CallToolResult, any, error) {
	desc := map[string]any{"path": filepath.ToSlash(rel)}
	for _, key := range []string{"size", "type", "etag", "digest", "name"} {
		if val, ok := info[key]; ok && nil != val {
			desc[key] = val
		}
	}
	return answer(desc)
}

// fileHandleFor names the record by the query's fields and returns the
// slot's handle.
func fileHandleFor(client *sdk.ProjectNameSDK, name string, slot string, record map[string]any) fileHandle {
	switch strings.ToLower(name) {
	// <[SLOT:fileHandles]>
	}
	return nil
}
