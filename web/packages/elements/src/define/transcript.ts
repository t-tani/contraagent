// Registers <cae-transcript>, and the <cae-elapsed> it draws times with.
import { defineElement } from '../core/define.js';
import { CaeElapsed } from '../count/elapsed.js';
import { CaeTranscript } from '../transcript/transcript.js';

defineElement('cae-transcript', CaeTranscript);
defineElement('cae-elapsed', CaeElapsed);

// The classes, and the events' types (`HTMLElementEventMap`), for a page that imports only this entry.
export { CaeTranscript };
export type { CaeEventMap } from '../core/events.js';
