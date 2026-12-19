// The questions a task's coding agent asks the flow code while it runs, and their
// answers (`TaskDetail.asks`, the run feed's `asks`).
import type { AnswerNoValue } from '@contraagent/api';
import { msg, str } from '@lit/localize';

/** `1 question`, `3 questions`: how many questions a life of the task holds. */
export const questionsCount = (n: number): string => (n === 1 ? msg('1 question') : msg(str`${n} questions`));

/** The label before a question's answer: its JSON, or why it has none. */
export const answerLabel = (): string => msg('Answer', { desc: 'The label before the answer to a question' });

/** An answer an agent session of the task was handed, by its `ask` tool; the tooltip says when and which session. */
export const answerHandedText = (): string =>
  msg('handed', { desc: 'An answer given to an agent session of the task that asked, as its ask tool read it' });

/** An answer the run sent with no value, after the reason it records: no flow call read the questions, or nothing else would answer. */
export const noValueText = (why: AnswerNoValue): string =>
  why === 'no_reader'
    ? msg('no reader', { desc: 'An answer with no value: no part of the flow code read the questions of the task' })
    : msg('no answer', { desc: 'An answer with no value: nothing else in the run would answer the question' });

/** `Question #2`: a question of a task, numbered from 1, as a fact after its task's status. */
export const questionNumber = (n: number): string => msg(str`Question #${n}`);
