/* Small helpers around the tree-sitter API for Him.Syntax.TreeSitter:
 * functions that take or return TSNode by value cannot be called through
 * Haskell's FFI, and one call per highlight request is cheaper than one per
 * capture. */
#include <stdbool.h>
#include <stdint.h>
#include <tree_sitter/api.h>

/* Parse a whole text (no previous tree yet: full parse). */
TSTree *him_ts_parse(TSParser *parser, const char *text, uint32_t length)
{
    return ts_parser_parse_string(parser, NULL, text, length);
}

/* Run a query over the bytes [start, end) of a tree. For each capture of
 * each match, HIM_CAPTURE_WORDS numbers are written to out: match number,
 * pattern index, capture index, start byte, end byte, start row, start
 * column (bytes), end row, end column, the node's symbol (its kind) and its
 * id (two words, low first). Captures of one match are consecutive. Returns
 * the number of captures, or -1 when more than max would be needed. */
#define HIM_CAPTURE_WORDS 12
int32_t him_ts_query(TSQueryCursor *cursor, const TSQuery *query, const TSTree *tree,
                     uint32_t start, uint32_t end, uint32_t *out, uint32_t max)
{
    TSNode root = ts_tree_root_node(tree);
    ts_query_cursor_set_byte_range(cursor, start, end);
    ts_query_cursor_exec(cursor, query, root);
    TSQueryMatch match;
    uint32_t n = 0, match_no = 0;
    while (ts_query_cursor_next_match(cursor, &match)) {
        for (uint16_t i = 0; i < match.capture_count; i++) {
            if (n >= max)
                return -1;
            TSNode node = match.captures[i].node;
            TSPoint s = ts_node_start_point(node), e = ts_node_end_point(node);
            uint32_t *r = out + HIM_CAPTURE_WORDS * n;
            uintptr_t id = (uintptr_t)node.id;
            r[0] = match_no;
            r[1] = match.pattern_index;
            r[2] = match.captures[i].index;
            r[3] = ts_node_start_byte(node);
            r[4] = ts_node_end_byte(node);
            r[5] = s.row;
            r[6] = s.column;
            r[7] = e.row;
            r[8] = e.column;
            r[9] = ts_node_symbol(node);
            r[10] = (uint32_t)id;
            r[11] = (uint32_t)((uint64_t)id >> 32);
            n++;
        }
        match_no++;
    }
    return (int32_t)n;
}

/* The nodes around the bytes [start, end) of a tree: the smallest node
 * spanning them (named, if named is set), then its ancestors (only the
 * named ones, if named) up to the root. For each node these words are
 * written to out: its id (two words, low first), start byte, end byte,
 * start row, end row, symbol, and the number of its children (named ones
 * only, if named) followed by each child's start and end byte, or 0 when
 * children is not set. Returns the number of words, or -1 when more than
 * max would be needed. */
int32_t him_ts_chain(const TSTree *tree, uint32_t start, uint32_t end, bool named, bool children,
                     uint32_t *out, uint32_t max)
{
    TSNode root = ts_tree_root_node(tree);
    TSNode node = named ? ts_node_named_descendant_for_byte_range(root, start, end)
                        : ts_node_descendant_for_byte_range(root, start, end);
    uint32_t n = 0;
    while (!ts_node_is_null(node)) {
        if (!named || ts_node_is_named(node)) {
            uint32_t count = children ? (named ? ts_node_named_child_count(node) : ts_node_child_count(node)) : 0;
            if (n + 8 + 2 * count > max)
                return -1;
            uintptr_t id = (uintptr_t)node.id;
            out[n++] = (uint32_t)id;
            out[n++] = (uint32_t)((uint64_t)id >> 32);
            out[n++] = ts_node_start_byte(node);
            out[n++] = ts_node_end_byte(node);
            out[n++] = ts_node_start_point(node).row;
            out[n++] = ts_node_end_point(node).row;
            out[n++] = ts_node_symbol(node);
            out[n++] = count;
            for (uint32_t i = 0; i < count; i++) {
                TSNode child = named ? ts_node_named_child(node, i) : ts_node_child(node, i);
                out[n++] = ts_node_start_byte(child);
                out[n++] = ts_node_end_byte(child);
            }
        }
        node = ts_node_parent(node);
    }
    return (int32_t)n;
}

static uint32_t *put_node(uint32_t *out, TSNode node)
{
    uintptr_t id = (uintptr_t)node.id;
    out[0] = (uint32_t)id;
    out[1] = (uint32_t)((uint64_t)id >> 32);
    out[2] = ts_node_start_byte(node);
    out[3] = ts_node_end_byte(node);
    return out + 4;
}

/* The nodes an indent computation at byte pos needs (Helix's indent
 * algorithm, see Him.Syntax.TreeSitter). Each node is four words: its id
 * (two words, low first), start byte and end byte. Written to out:
 *   the number of nodes from the deepest node at pos up to the root, then
 *   those nodes, innermost first;
 *   the number of nodes from the deepest node directly before pos (the last
 *   descendant of the last child of the deepest node that ends at or before
 *   pos) up to, not including, the deepest node at pos, then those nodes;
 *   when new_line is set and there is one: 1, the body a new line at pos
 *   would open (the next sibling, starting at or after pos, of the first
 *   ancestor of the node before pos that ends at or before pos), then its
 *   parent's id (two words); else 0.
 * Returns the number of words, or -1 when more than max would be needed. */
int32_t him_ts_indent_context(const TSTree *tree, uint32_t pos, bool new_line, uint32_t *out, uint32_t max)
{
    TSNode root = ts_tree_root_node(tree);
    TSNode node = ts_node_descendant_for_byte_range(root, pos, pos);
    uint32_t *start = out, *end = out + max;
    uint32_t count = 0;
    for (TSNode n = node; !ts_node_is_null(n); n = ts_node_parent(n))
        count++;
    if (out + 1 + 4 * count > end)
        return -1;
    *out++ = count;
    for (TSNode n = node; !ts_node_is_null(n); n = ts_node_parent(n))
        out = put_node(out, n);

    /* The node directly before pos. */
    TSNode prec = {0};
    bool have_prec = false;
    uint32_t children = ts_node_child_count(node);
    for (uint32_t i = 0; i < children; i++) {
        TSNode child = ts_node_child(node, i);
        if (ts_node_end_byte(child) <= pos) {
            prec = child;
            have_prec = true;
        }
    }
    if (have_prec)
        while (ts_node_child_count(prec) > 0)
            prec = ts_node_child(prec, ts_node_child_count(prec) - 1);
    count = 0;
    if (have_prec)
        for (TSNode n = prec; !ts_node_is_null(n) && !ts_node_eq(n, node); n = ts_node_parent(n))
            count++;
    if (out + 1 + 4 * count + 7 > end)
        return -1;
    *out++ = count;
    if (have_prec)
        for (TSNode n = prec; !ts_node_is_null(n) && !ts_node_eq(n, node); n = ts_node_parent(n))
            out = put_node(out, n);

    /* The body a new line would open. */
    bool found = false;
    if (new_line && have_prec) {
        TSNode n = prec;
        for (TSNode parent = ts_node_parent(n); !found && !ts_node_is_null(parent); n = parent, parent = ts_node_parent(n)) {
            if (ts_node_end_byte(n) > pos)
                break;
            TSNode next = ts_node_next_sibling(n);
            if (!ts_node_is_null(next) && ts_node_start_byte(next) >= pos) {
                *out++ = 1;
                out = put_node(out, next);
                uintptr_t id = (uintptr_t)parent.id;
                *out++ = (uint32_t)id;
                *out++ = (uint32_t)((uint64_t)id >> 32);
                found = true;
            }
        }
    }
    if (!found)
        *out++ = 0;
    return (int32_t)(out - start);
}
