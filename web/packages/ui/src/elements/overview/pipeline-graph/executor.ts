// Who runs a kind's tasks, as the graph draws it before a node's name, in the legend,
// the node table, a loop's passes and the card: a prompt in a square for an agent
// task, a lambda for a Python task.
import { css } from 'lit';

/** An agent task's mark in the agent's colour (an identity), a Python task's in the muted text's; in the text's in forced colours. */
export const executorMarkStyles = css`
  .prompt-ic { color: var(--agent); }
  .lambda-ic { color: var(--text-muted); }
  @media (forced-colors: active) {
    .prompt-ic, .lambda-ic { color: CanvasText; }
  }
`;
