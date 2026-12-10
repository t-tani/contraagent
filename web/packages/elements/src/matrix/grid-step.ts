// Moving across a grid of marks with the keys: the marks of a table of rows and columns.

type Marks = readonly (readonly boolean[])[];
type Cell = [number, number];

/**
 * Where a key moves in a grid of marks (`has[r][c]`: a mark there), from (`r`, `c`):
 * left and right to the next mark in the row, up and down to the nearest row with a
 * mark in the column, Home and End to the row's first and last, with Ctrl to the
 * first and last row's, PageUp and PageDown `page` rows. Null when it does not move.
 */
export function gridStep(
  has: readonly (readonly boolean[])[],
  r: number,
  c: number,
  key: string,
  ctrl = false,
  page = 10,
): [number, number] | null {
  switch (key) {
    case 'ArrowRight':
      return alongRow(has, r, c, 1);
    case 'ArrowLeft':
      return alongRow(has, r, c, -1);
    case 'ArrowDown':
      return alongColumn(has, r, c, 1);
    case 'ArrowUp':
      return alongColumn(has, r, c, -1);
    case 'Home': {
      const i = ctrl ? has.findIndex(hasMark) : r;
      return markAt(i, has[i]?.indexOf(true) ?? -1);
    }
    case 'End': {
      const i = ctrl ? has.findLastIndex(hasMark) : r;
      return markAt(i, has[i]?.lastIndexOf(true) ?? -1);
    }
    case 'PageDown':
      return byPage(has, r, c, page);
    case 'PageUp':
      return byPage(has, r, c, -page);
    default:
      return null;
  }
}

const hasMark = (row: readonly boolean[]): boolean => row.includes(true);

/** The cell (`i`, `j`); null when `j` is -1, no mark. */
const markAt = (i: number, j: number): Cell | null => (j < 0 ? null : [i, j]);

/** The next mark of row `r` from column `c`, to the right (`s` 1) or the left (-1). */
function alongRow(has: Marks, r: number, c: number, s: 1 | -1): Cell | null {
  const row = has[r] ?? [];
  for (let j = c + s; j >= 0 && j < row.length; j += s) if (row[j]) return [r, j];
  return null;
}

/**
 * The next row down (`s` 1) or up (-1) from row `r` with a mark in column `c`; when no
 * row has one there, the next row with any mark, at its mark nearest to column `c`.
 */
function alongColumn(has: Marks, r: number, c: number, s: 1 | -1): Cell | null {
  const inColumn = nextRow(has, r, s, (row) => row[c] === true);
  if (inColumn >= 0) return [inColumn, c];
  const i = nextRow(has, r, s, hasMark);
  return markAt(i, nearestMark(has[i] ?? [], c));
}

/** The first row after row `r`, down (`s` 1) or up (-1), that `test` accepts; -1 when none does. */
function nextRow(has: Marks, r: number, s: 1 | -1, test: (row: readonly boolean[]) => boolean): number {
  for (let i = r + s; i >= 0 && i < has.length; i += s) if (test(has[i] ?? [])) return i;
  return -1;
}

/**
 * A page of `rows` rows from row `r`, down (negative: up), kept in the grid: the
 * farthest row with a mark up to there, at its mark nearest to column `c`.
 */
function byPage(has: Marks, r: number, c: number, rows: number): Cell | null {
  const s = Math.sign(rows);
  const target = Math.max(0, Math.min(has.length - 1, r + rows));
  for (let i = target; (i - r) * s > 0; i -= s) {
    const row = has[i] ?? [];
    if (hasMark(row)) return [i, nearestMark(row, c)];
  }
  return null;
}

/** The column of the mark in `row` nearest to column `c`, the left one of two as near; -1 when none. */
function nearestMark(row: readonly boolean[], c: number): number {
  let best = -1;
  row.forEach((mark, j) => {
    if (mark && (best < 0 || Math.abs(j - c) < Math.abs(best - c))) best = j;
  });
  return best;
}
