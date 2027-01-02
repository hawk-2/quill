import { expect, test } from "bun:test";
import { blake3 } from "@noble/hashes/blake3";

const square = {
  domain: "real",
  check: "candidate_root",
  candidate: [-2, 1],
  nodes: [{ variable: "x" }, { mul: [0, 0] }, { integer: 4 }],
  left: 1,
  right: 2,
};
function check(request: unknown, outcome: string) {
  const stdin = Buffer.from(
    typeof request === "string" ? request : JSON.stringify(request),
  );
  const result = Bun.spawnSync(["./zig-out/bin/quill-verify"], {
    stdin,
    stdout: "pipe",
    stderr: "pipe",
    timeout: 4000,
  });
  expect(result.signalCode).toBeUndefined();
  expect(result.exitCode).toBe(0);
  const value = JSON.parse(result.stdout.toString());
  if (outcome === "inconclusive") expect(value).toEqual({ outcome });
  else
    expect(value).toEqual({
      outcome,
      domain: "real",
      verifier: "quill-poly-1/symengine-0.14.0",
      scope: (request as typeof square).check,
      input_blake3: Buffer.from(blake3(stdin)).toString("hex"),
    });
}

test("exact substitution checks one point on both sides", () => {
  check(square, "passed");
  check({ ...square, candidate: [4, 2] }, "passed");
  check({ ...square, candidate: [7, 3] }, "failed");
  check({ ...square, right: 0, candidate: [1, 1] }, "passed");
});
const polynomial = {
  domain: "real",
  check: "equivalent",
  nodes: [
    { variable: "x" },
    { integer: 1 },
    { sub: [0, 1] },
    { add: [0, 1] },
    { mul: [2, 3] },
    { mul: [0, 0] },
    { sub: [5, 1] },
  ],
  left: 4,
  right: 6,
};
test("expanded polynomial identities", () => {
  check(polynomial, "passed");
  check({ ...polynomial, right: 5 }, "failed");
});
test("antiderivative permits an additive constant", () => {
  const input = {
    ...polynomial,
    check: "antiderivative",
    nodes: [
      ...polynomial.nodes,
      { rational: [1, 2] },
      { mul: [5, 7] },
      { add: [8, 1] },
    ],
    left: 0,
    right: 9,
  };
  check(input, "passed");
  check({ ...input, right: 5 }, "failed");
});
test("unsupported and malformed inputs stay inconclusive", () => {
  for (const overrides of [
    { candidate: [1, 0] },
    { candidate: null },
    { domain: "complex" },
    { check: "solve" },
    { left: 3 },
    { nodes: [{ add: [0, 1] }, ...square.nodes] },
    { nodes: [...square.nodes, { rational: [1, -1] }] },
    { nodes: [...square.nodes, { script: "x" }] },
    { nodes: Array(129).fill({ integer: 1 }) },
    { check: "equivalent" },
    { extra: true },
  ])
    check({ ...square, ...overrides }, "inconclusive");
  check("{", "inconclusive");
  check(JSON.stringify(square) + " ".repeat(16384), "inconclusive");
});
test("shared subexpressions cannot evade work limits", () => {
  for (const [prefix, count] of [
    [[{ integer: 2 }], 10],
    [[{ variable: "x" }], 6],
    [[{ variable: "x" }, { integer: 1 }, { add: [0, 1] }], 4],
  ] as const) {
    const nodes: unknown[] = [...prefix];
    for (let i = 0; i < count; i++) {
      const j = nodes.length - 1;
      nodes.push({ mul: [j, j] });
    }
    check(
      { ...polynomial, nodes, left: nodes.length - 1, right: 0 },
      "inconclusive",
    );
  }
});
