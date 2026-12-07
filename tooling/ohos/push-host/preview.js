// Only user-facing prose belongs in a notification. Strip code, links and paths.
// Omit a whole preview if it resembles a credential, before truncation.
export function snippet(value, limit = 120) {
  if (typeof value !== 'string') return '';
  if (/(?:-----BEGIN |\bbearer\s+\S|\b(?:cookie|authorization|password|passwd|token|secret|api[_ -]?key)\s*[:=]|(?:密码|密钥|令牌)\s*[:：=]|\b(?:sk-|gh[pousr]_|github_pat_|eyJ)[\w.-]{8,}|\b[A-Za-z0-9_+/=-]{32,})/i.test(value)) return '';
  const plain = value.replace(/```[\s\S]*?(?:```|$)|`[^`\n]*(?:`|$)/g, ' ')
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/https?:\/\/\S+/gi, ' ')
    .replace(/(?:^|[\s(])(?:[A-Za-z]:[\\/]|~?\/|\\\\)[^\s)]+/g, ' ')
    .replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069*#]/g, ' ').replace(/\s+/g, ' ').trim();
  const chars = [...plain];
  return chars.length > limit ? chars.slice(0, limit - 1).join('') + '…' : plain;
}

export function workspaceLabel(ctx, id, session) {
  session ??= ctx.get?.('sessions')?.get(id);
  const cwd = session?.header?.cwd;
  const projects = ctx.get?.('workspaceRegistry')?.list() ?? [];
  const project = projects.find(p => p.sessionIds?.includes(id)) ?? projects.find(p => cwd && p.path === cwd);
  const last = s => typeof s === 'string' ? s.split(/[\\/]/).filter(Boolean).pop() : '';
  return snippet(last(project?.title), 40) || snippet(last(project?.path ?? cwd), 40);
}

export function assistantPreview(data) {
  const parts = data?.message?.content;
  if (data?.interrupted || !Array.isArray(parts) || parts.some(p => p.type === 'tool-call' || p.type === 'tool_call')) return '';
  return snippet(parts.filter(p => p.type === 'text').map(p => p.text).join(' '));
}

export function toolLabel(name) {
  if (typeof name !== 'string' || !/^[\w.-]{1,60}$/.test(name)) return '';
  return ({bash:'运行终端命令',pwsh:'运行终端命令',edit:'编辑文件',write:'写入文件',web_fetch:'打开网页',web_search:'搜索网页'})[name] ?? `使用 ${name}`;
}
