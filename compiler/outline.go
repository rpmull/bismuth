package compiler

import (
	"sort"
	"strings"
)

// OutlineItem is a declaration in a file's outline (document symbols).
type OutlineItem struct {
	Name     string
	Kind     EntKind
	TypeKind string // for EType: struct, enum, type, distinct
	Detail   string
	// Start and End span the whole declaration; Sel is its name.
	Start, End, Sel Loc
	Children        []OutlineItem
}

// Outline lists the declarations of a parsed file.
func Outline(f *SrcFile) []OutlineItem {
	if f == nil || f.AST == nil {
		return nil
	}
	ast := f.AST
	var out []OutlineItem
	item := func(name string, k EntKind, p Pos, detail string) OutlineItem {
		sel := f.NameAfter(locOf(p), name)
		st := f.declStart(sel)
		if locOf(p).Less(st) {
			st = locOf(p)
		}
		start, end := f.DeclExtent(st)
		return OutlineItem{Name: name, Kind: k, Detail: detail, Start: start, End: end, Sel: sel}
	}
	fnDetail := func(fd *FnDecl) string {
		return strings.TrimSuffix(collapse(f.textUntil(f.declStart(f.NameAfter(locOf(fd.Pos), fd.Name)), "->", ";", "{")), " unsafe")
	}
	for _, sd := range ast.Structs {
		it := item(sd.Name, EType, sd.Pos, "struct")
		it.TypeKind = "struct"
		for _, fd := range sd.Fields {
			if fd.Name == "" {
				continue
			}
			it.Children = append(it.Children, item(fd.Name, EField, fd.Pos, TypeExprString(fd.Type)))
		}
		out = append(out, it)
	}
	for _, ed := range ast.Enums {
		it := item(ed.Name, EType, ed.Pos, "enum")
		it.TypeKind = "enum"
		for _, vd := range ed.Variants {
			c := item(vd.Name, EVariant, vd.Pos, "")
			c.Start, c.End = c.Sel, Loc{c.Sel.File, c.Sel.Line, c.Sel.Col + len(vd.Name)}
			it.Children = append(it.Children, c)
		}
		out = append(out, it)
	}
	for _, td := range ast.Types {
		it := item(td.Name, EType, td.Pos, TypeExprString(td.Type))
		it.TypeKind = "type"
		if td.Distinct {
			it.TypeKind = "distinct"
		}
		out = append(out, it)
	}
	for _, cd := range ast.Consts {
		out = append(out, item(cd.Name, EConst, cd.Pos, TypeExprString(cd.Type)))
	}
	for _, fd := range ast.Fns {
		out = append(out, item(fd.Name, EFunc, fd.Pos, fnDetail(fd)))
	}
	for _, id := range ast.Impls {
		name := "impl " + TypeExprString(id.Target)
		start, end := f.DeclExtent(locOf(id.Pos))
		it := OutlineItem{Name: name, Kind: EType, TypeKind: "impl", Start: start, End: end, Sel: start}
		for _, fd := range id.Fns {
			it.Children = append(it.Children, item(fd.Name, EMethod, fd.Pos, fnDetail(fd)))
		}
		out = append(out, it)
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Start.Less(out[j].Start) })
	return out
}

// ParseOutline parses src on its own (no checking) and returns its outline,
// for workspace-wide symbol search.
func ParseOutline(path, src string) []OutlineItem {
	f := NewSrcFile(path, src)
	var d Diags
	f.AST = ParseFile(path, src, &d)
	return Outline(f)
}
