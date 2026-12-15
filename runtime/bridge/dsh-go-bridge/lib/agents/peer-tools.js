// The tools every agent here gets for talking to the others (peers.js), as MCP and DSH
// both describe tools. Every session carries these words, so they stay few.

/** What an agent that looks tools up is told there is to find. */
export const PEER_ABOUT = 'Talk to the other agents on this machine, such as Claude, Codex or DSH: ask one for a review, a second opinion '
  + 'or a piece of work, answer what it asks you, and wait for its answer.';

export const PEER_TOOLS = [
  {
    name: 'peers',
    description: 'See which other agents are here and which conversations they have open.',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'send',
    description: 'Ask, tell or answer another agent. `to` an agent name (from peers) starts a conversation with it in this folder; '
      + '`to` an address goes on with that one. Say what you want, how to tell it is done, and which files matter: it cannot see '
      + 'this conversation. Name files and messages instead of copying them. An ask is answered later: use wait, or end your turn and be woken.',
    inputSchema: {
      type: 'object',
      properties: {
        to: { type: 'string', description: 'An agent name or an address.' },
        message: { type: 'string', description: 'Its first line is the point in one sentence, for people who only glance; the rest follows.' },
        reply_to: { type: 'string', description: 'The ask this answers, such as a7, instead of `to`.' },
        expect_reply: { type: 'boolean', description: 'false: only a note, nobody is woken for it. Default true.' },
        cancel: { type: 'string', description: 'Take back this ask of yours; nothing else is needed.' },
      },
    },
  },
  {
    name: 'wait',
    description: 'Wait for answers to what you asked in this turn. Others may ask you something meanwhile; answer that first.',
    inputSchema: { type: 'object', properties: { seconds: { type: 'number', description: 'At most 150, the default.' } } },
  },
  {
    name: 'read',
    description: 'Read the last messages of another conversation, oldest first.',
    inputSchema: {
      type: 'object',
      properties: {
        from: { type: 'string', description: 'An address from peers, or an ask whose answer came cut.' },
        count: { type: 'number', description: 'Default 5. With 1 the message comes whole.' },
        before: { type: 'string', description: 'Only messages before this id.' },
      },
      required: ['from'],
    },
  },
];
