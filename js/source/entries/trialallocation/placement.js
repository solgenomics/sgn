// Where the plots of a trial go in the field. Rows and columns are 0-based.

// Cells taken by a trial whose first plot is dropped at (rowStart, colStart).
// Skipped cells (unused plots) are jumped over; a blocked cell stops the trial.
export function planCells({
  total,
  colsWanted,
  rowStart,
  colStart,
  rowStep,
  rows,
  cols,
  isBlocked,
  isSkipped,
}) {
  const coords = [];
  if (rowStart < 0 || colStart < 0 || rowStart >= rows || colStart >= cols) {
    return {
      coords,
      error: "Could not place trial: starting plot is outside the field.",
    };
  }

  let row = rowStart;
  let col = colStart;
  let rowPlots = 0;
  while (coords.length < total && row >= 0 && row < rows) {
    if (isBlocked(row, col)) {
      return {
        coords,
        error:
          "Could not place trial: the selected path contains another trial, border, or filler plot.",
      };
    }
    if (!isSkipped(row, col)) {
      coords.push([row, col]);
      rowPlots++;
    }
    col++;
    if (rowPlots === colsWanted || col >= cols) {
      row += rowStep;
      col = colStart;
      rowPlots = 0;
    }
  }

  if (coords.length < total) {
    return {
      coords,
      error:
        "Could not place trial: not enough available plots from this starting position.",
    };
  }
  return { coords, error: "" };
}

// Top left cell of the first free rectangle, or null
export function findFreeSpot({ rows, cols, height, width, isTaken }) {
  // taken[r][c]: taken cells above and to the left of (r, c)
  const taken = [new Array(cols + 1).fill(0)];
  for (let r = 0; r < rows; r++) {
    taken.push([0]);
    for (let c = 0; c < cols; c++) {
      taken[r + 1].push(
        taken[r][c + 1] +
          taken[r + 1][c] -
          taken[r][c] +
          (isTaken(r, c) ? 1 : 0),
      );
    }
  }
  for (let r = 0; r + height <= rows; r++) {
    for (let c = 0; c + width <= cols; c++) {
      const count =
        taken[r + height][c + width] -
        taken[r][c + width] -
        taken[r + height][c] +
        taken[r][c];
      if (!count) return { row: r, col: c };
    }
  }
  return null;
}
