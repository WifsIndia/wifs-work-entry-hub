/** Lowercase 3–30 printable ASCII characters with no spaces (letters, numbers, and any symbol including @). */
export const USERNAME_RE = /^(?!.*[A-Z])[!-~]{3,30}$/;
export const USERNAME_ERROR = "Username must be 3–30 characters with no spaces.";