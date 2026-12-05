/** A failed server call (status is null for network/local errors). */
export class ApiError extends Error {
	constructor(public status: number | null, public code: string, message: string) {
		super(message);
	}
}
