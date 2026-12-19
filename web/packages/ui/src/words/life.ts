// The task view of a task's lives (`TaskView` `life`): what the task sent while it ran (its
// emitted rows and its questions) and what it was sent (notices, and the answers to its
// questions), one life at a time.
import { msg } from '@lit/localize';

/** The task view that shows them. */
export const lifeViewLabel = (): string =>
  msg('Sent and received', {
    id: 'view-life',
    desc: 'Tab: what a task sent while it ran (emitted rows, questions) and what it was sent (notices, answers)',
  });

/** What the view shows, as its tooltip says it: a noun phrase and the code's names. */
export const lifeViewTip = (): string =>
  msg('Rows the task emitted, its questions with their answers, and the notices sent to it (emits, asks, notices)');

/** The choice of the life shown, for a screen reader: each option is a start of the run that ran the task. */
export const lifeChoiceLabel = (): string =>
  msg('Start of the run', {
    desc: 'The buttons that choose the start of the run (the first, or a resumed one) whose rows, questions and notices are shown',
  });

/** The column of when each row was emitted, each question asked and each notice sent. */
export const sentAtHeader = (): string => msg('Sent at', { desc: 'Column: when a row was emitted, a question asked, or a notice sent' });

/** The label before a notice's text. */
export const noticeLabel = (): string => msg('Notice', { desc: 'The label before the text of a notice sent to a task' });
