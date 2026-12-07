import { constants, createPrivateKey, sign } from 'node:crypto';

const text = {
  approval: '有操作等待你审批', question: '有问题等待你回答', done: '任务已完成', failed: '任务未能完成',
  'dsbot-bot': 'Bot 有新消息', 'dsbot-room': 'Bot 群聊有新消息',
};
const encode = obj => Buffer.from(JSON.stringify(obj)).toString('base64url');
export function createHuaweiSender(account, fetchImpl = fetch) {
  const {project_id: project, sub_account: issuer, key_id: kid, private_key: pem} = account;
  if (!/^\d{1,64}$/.test(project) || !issuer || !kid) throw new Error('PUSH_ACCOUNT_INVALID');
  const key = createPrivateKey(pem);
  if (!['rsa', 'rsa-pss'].includes(key.asymmetricKeyType)) throw new Error('PUSH_ACCOUNT_INVALID');
  const url = `https://push-api.cloud.huawei.com/v3/${project}/messages:send`;
  let jwt, expires = 0;
  return async (row, event, signal) => {
    const now = Math.floor(Date.now() / 1000);
    if (now >= expires - 60) {
      expires = now + 3600;
      const unsigned = `${encode({alg: 'PS256', typ: 'JWT', kid})}.${encode({iss: issuer, aud: 'https://oauth-login.cloud.huawei.com/oauth2/v3/token', iat: now, exp: expires})}`;
      const signature = sign('sha256', Buffer.from(unsigned), {key, padding: constants.RSA_PKCS1_PSS_PADDING, saltLength: 32});
      jwt = `${unsigned}.${signature.toString('base64url')}`;
    }
    const response = await fetchImpl(url, {
      method: 'POST', redirect: 'error', signal: AbortSignal.any([signal, AbortSignal.timeout(10000)]),
      headers: {'content-type': 'application/json', authorization: `Bearer ${jwt}`, 'push-type': '0'},
      body: JSON.stringify({target: {token: [row.token]}, pushOptions: {ttl: 3600}, payload: {notification: {
        title: event.workspace || 'dsh-Go', body: [text[event.kind], event.summary].filter(Boolean).join(' · '), category: 'WORK', foregroundShow: ['done', 'approval', 'question'].includes(event.kind),
        clickAction: {actionType: 0, data: {dshGoHost: row.binding, dshGoKind: event.target, dshGoSession: event.id}},
      }}}),
    });
    const result = await response.json();
    const code = String(result?.code);
    if (!response.ok || code !== '80000000') {
      // Huawei may echo invalid tokens in its response. Keep only the numeric status.
      throw new Error(`PUSH_REJECTED_${response.status}_${/^\d{8}$/.test(code) ? code : 'UNKNOWN'}`);
    }
    return typeof result.requestId === 'string' && /^[a-zA-Z0-9_-]{1,80}$/.test(result.requestId) ? result.requestId : undefined;
  };
}
