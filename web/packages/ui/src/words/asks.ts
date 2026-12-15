// The questions a task's coding agent asks the flow code while it runs, and their
// answers (`TaskDetail.asks`, the run feed's `asks`).
import type { AnswerNoValue } from '@contraagent/api';
import { msg, str } from '@lit/localize';

/** The task view that shows the questions a task asked. */
export const asksLabel = (): string => msg('Questions', { desc: 'Tab: the questions a task asked the flow code while it ran' });

/** What the questions are, as the view's tooltip says it: a noun phrase and the code's name. */
export const asksTip = (): string => msg('Questions to the flow code and their answers (asks)');

/** The column of each question's JSON. */
export const questionHeader = (): string => msg('Question', { desc: 'Column: the JSON of a question a task asked' });

/** The column of each question's answer: its JSON, or why it has none. */
export const answerHeader = (): string => msg('Answer', { desc: 'Column: the answer to a question' });

/** The column of when the answer was handed to a session of the task. */
export const answerHandedHeader = (): string =>
  msg('Handed', { desc: 'Column: when an answer was handed to an agent session of the task that asked' });

/** The column of when each question was asked. */
export const askedAtHeader = (): string => msg('Asked at');

/** An answer the run sent with no value, after the reason it records: no flow call read the questions, or nothing else would answer. */
export const noValueText = (why: AnswerNoValue): string =>
  why === 'no_reader'
    ? msg('no reader', { desc: 'An answer with no value: no part of the flow code read the questions of the task' })
    : msg('no answer', { desc: 'An answer with no value: nothing else in the run would answer the question' });

/** `Question #2`: a question of a task, numbered from 1, as a fact after its task's status. */
export const questionNumber = (n: number): string => msg(str`Question #${n}`);
