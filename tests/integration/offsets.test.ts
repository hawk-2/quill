import { expect, test } from "bun:test";
import { textRange } from "../../web/packages/quill-reader/offsets";
test("highlights use only complete UTF-8 scalars at canonical offsets", () => {
  const text = "aé数学🪶z";
  expect(textRange(text, 1, 3)).toEqual([1, 2]);
  expect(textRange(text, 3, 9)).toEqual([2, 4]);
  expect(textRange(text, 9, 13)).toEqual([4, 6]);
  expect(textRange(text, 13, 14)).toEqual([6, 7]);
  for (const [start, end] of [
    [-1, 3],
    [2, 3],
    [0, 2],
    [9, 12],
    [9, 15],
    [3, 3],
    [5, 1],
  ] as const)
    expect(textRange(text, start, end)).toBeUndefined();
  expect(textRange("a".repeat(4097), 0, 4097)).toBeUndefined();
});
