// No 0/O/1/I/L so codes survive being read aloud or typed from a screenshot.
export const CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
export const CODE_LENGTH = 6;

const CODE_PATTERN = new RegExp(`^[${CODE_ALPHABET}]{${CODE_LENGTH}}$`);

// Largest multiple of the alphabet size below 256; bytes at or above it are
// redrawn so every character is equally likely.
const UNBIASED_LIMIT = 256 - (256 % CODE_ALPHABET.length);

export function generateCode(): string {
	let code = "";
	while (code.length < CODE_LENGTH) {
		for (const byte of crypto.getRandomValues(new Uint8Array(CODE_LENGTH * 2))) {
			if (byte < UNBIASED_LIMIT && code.length < CODE_LENGTH) {
				code += CODE_ALPHABET[byte % CODE_ALPHABET.length];
			}
		}
	}
	return code;
}

/** Upper-cases user input; returns null when it can't be a room code. */
export function normalizeCode(input: string): string | null {
	const code = input.toUpperCase();
	return CODE_PATTERN.test(code) ? code : null;
}
