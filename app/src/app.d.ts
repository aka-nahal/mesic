declare global {
	namespace App {
		interface PageState {
			/** The player sheet is open over the page (a shallow history entry; Back closes it). */
			sheet?: boolean;
			/** The full-screen stage is open (a shallow history entry; Back leaves it). */
			stage?: boolean;
		}
	}
}
export {};
