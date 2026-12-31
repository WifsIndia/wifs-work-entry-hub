import { describe, expect, it } from "vitest";
import { USERNAME_RE } from "@/lib/username";

describe("username validation", () => {
  it("allows letters, numbers, and any non-space symbol including @", () => {
    expect(USERNAME_RE.test("rahul.patil")).toBe(true);
    expect(USERNAME_RE.test("rahul@wifs")).toBe(true);
    expect(USERNAME_RE.test("user#1!$&*+?/~")).toBe(true);
    expect(USERNAME_RE.test("a@b")).toBe(true);
    expect(USERNAME_RE.test("a".repeat(30))).toBe(true);
  });

  it("rejects spaces, uppercase letters, and out-of-range lengths", () => {
    expect(USERNAME_RE.test("rahul patil")).toBe(false);
    expect(USERNAME_RE.test("ab")).toBe(false);
    expect(USERNAME_RE.test("a".repeat(31))).toBe(false);
    expect(USERNAME_RE.test("Rahul")).toBe(false);
    expect(USERNAME_RE.test("user\tname")).toBe(false);
  });
});