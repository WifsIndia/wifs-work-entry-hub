export const TEST_SETUP_COLUMNS = ["name", "username", "email", "role"] as const;

export const TEST_SETUP_ROLES = ["admin", "hr", "manager", "ado", "agent", "employee", "company_manager"] as const;
export type TestSetupRole = (typeof TEST_SETUP_ROLES)[number];

export type TestSetupRow = {
  line: number;
  name: string;
  username: string;
  email: string;
  roleText: string;
  role: TestSetupRole | null;
};

export type TestSetupCreateInput = {
  full_name: string;
  username: string;
  email: string;
  password: string;
  role: TestSetupRole;
};

export type TestSetupResult = {
  row: TestSetupRow;
  status: "created" | "skipped" | "failed";
  reason: string;
};

const ROLE_LOOKUP: Record<string, TestSetupRole> = {
  admin: "admin",
  hr: "hr",
  manager: "manager",
  "wifs manager": "manager",
  wifs_manager: "manager",
  "wifs-manager": "manager",
  ado: "ado",
  agent: "agent",
  employee: "employee",
  "company manager": "company_manager",
  company_manager: "company_manager",
  "company-manager": "company_manager",
};

export function parseTestSetupRole(value: string): TestSetupRole | null {
  return ROLE_LOOKUP[value.trim().toLowerCase().replace(/\s+/g, " ")] ?? null;
}

function parseCsv(text: string): string[][] {
  const records: string[][] = [];
  let record: string[] = [];
  let cell = "";
  let quoted = false;

  for (let i = 0; i < text.length; i++) {
    const char = text[i]!;
    if (quoted) {
      if (char === '"') {
        if (text[i + 1] === '"') {
          cell += '"';
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell += char;
      }
    } else if (char === '"' && cell.length === 0) {
      quoted = true;
    } else if (char === ",") {
      record.push(cell);
      cell = "";
    } else if (char === "\n" || char === "\r") {
      if (char === "\r" && text[i + 1] === "\n") i++;
      record.push(cell);
      cell = "";
      if (record.some((value) => value.trim())) records.push(record);
      record = [];
    } else {
      cell += char;
    }
  }

  if (quoted) throw new Error("A quoted CSV value is not closed.");
  if (cell.length || record.length) {
    record.push(cell);
    if (record.some((value) => value.trim())) records.push(record);
  }
  return records;
}

export function parseTestSetupCsv(text: string): TestSetupRow[] {
  const records = parseCsv(text);
  const header = records[0];
  if (!header) throw new Error("Paste CSV text with a header row.");
  const headers = header.map((value, index) => {
    const withoutBom = index === 0 ? value.replace(/^\uFEFF/, "") : value;
    return withoutBom.trim().toLowerCase();
  });
  const missing = TEST_SETUP_COLUMNS.filter((column) => !headers.includes(column));
  if (missing.length) throw new Error(`Missing required column${missing.length === 1 ? "" : "s"}: ${missing.join(", ")}.`);
  if (records.length === 1) throw new Error("No user rows found below the header.");

  return records.slice(1).map((cells, index) => {
    const value = (column: (typeof TEST_SETUP_COLUMNS)[number]) => cells[headers.indexOf(column)] ?? "";
    const roleText = value("role");
    return {
      line: index + 2,
      name: value("name"),
      username: value("username"),
      email: value("email"),
      roleText,
      role: parseTestSetupRole(roleText),
    };
  });
}

function normalized(value: string) {
  return value.trim().toLowerCase();
}

export async function createTestSetupUsers(
  rows: TestSetupRow[],
  existing: { emails: ReadonlySet<string>; usernames: ReadonlySet<string> },
  create: (input: TestSetupCreateInput) => Promise<unknown>,
): Promise<TestSetupResult[]> {
  const emails = new Set(existing.emails);
  const usernames = new Set(existing.usernames);
  const results: TestSetupResult[] = [];

  for (const row of rows) {
    const email = normalized(row.email);
    const username = normalized(row.username);
    const duplicateReasons: string[] = [];
    if (email && emails.has(email)) duplicateReasons.push("Email already exists.");
    if (username && usernames.has(username)) duplicateReasons.push("Username already exists.");
    if (duplicateReasons.length) {
      results.push({ row, status: "skipped", reason: duplicateReasons.join(" ") });
      continue;
    }
    if (!row.role) {
      results.push({
        row,
        status: "failed",
        reason: row.roleText.trim()
          ? `Unknown role "${row.roleText}".`
          : "Role is required.",
      });
      continue;
    }

    try {
      await create({
        full_name: row.name,
        username: row.username,
        email: row.email,
        password: row.username,
        role: row.role,
      });
      if (email) emails.add(email);
      if (username) usernames.add(username);
      results.push({ row, status: "created", reason: "Account created and email confirmed." });
    } catch (error) {
      results.push({
        row,
        status: "failed",
        reason: error instanceof Error ? error.message : "Could not create user.",
      });
    }
  }

  return results;
}
