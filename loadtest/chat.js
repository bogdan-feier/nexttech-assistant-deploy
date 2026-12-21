import http from 'k6/http';
import crypto from 'k6/crypto';
import encoding from 'k6/encoding';
import { check, sleep } from 'k6';

const BASE_URL = __ENV.BASE_URL || 'http://localhost';

const QUESTIONS = [
  'What does the project architecture document say about the backend?',
  'Which services make up the system?',
  'Where is the data stored?',
  'Summarize the project architecture in three sentences.',
];

export const options = {
  thresholds: {
    'http_req_duration{name:chat}': ['p(95)<60000'],
    checks: ['rate>0.99'],
  },
};

function accessToken() {
  const now = Math.floor(Date.now() / 1000);
  const part = (value) => encoding.b64encode(JSON.stringify(value), 'rawurl');
  const unsigned = `${part({ alg: 'HS256', typ: 'JWT' })}.${part({
    sub: __ENV.USER_ID,
    type: 'access',
    iat: now,
    exp: now + 3600,
  })}`;
  return `${unsigned}.${crypto.hmac('sha256', __ENV.JWT_SECRET, unsigned, 'base64rawurl')}`;
}

function finalEvent(body) {
  for (const block of (body || '').split(/\r?\n\r?\n/)) {
    const lines = block.split(/\r?\n/);
    if (lines.includes('event: final')) {
      const data = lines.find((line) => line.startsWith('data: '));
      return data ? JSON.parse(data.slice('data: '.length)) : null;
    }
  }
  return null;
}

function chatTurn(params, conversationId) {
  const question = QUESTIONS[Math.floor(Math.random() * QUESTIONS.length)];
  const res = http.post(
    `${BASE_URL}/api/v1/chat/stream`,
    JSON.stringify({ conversationId, content: question }),
    Object.assign({}, params, { tags: { name: 'chat' } }),
  );
  const final = res.status === 200 ? finalEvent(res.body) : null;
  check(res, { 'chat turn answered': () => final !== null });
  return final ? final.conversationId : null;
}

export default function () {
  const params = {
    headers: {
      'Content-Type': 'application/json',
      Cookie: `nexttech_access_token=${accessToken()}`,
    },
    timeout: '600s',
  };

  const conversationId = chatTurn(params, null);
  if (conversationId) {
    chatTurn(params, conversationId);
  }

  const list = http.get(`${BASE_URL}/api/v1/conversations`, params);
  check(list, { 'conversations listed': (r) => r.status === 200 });

  sleep(5);
}
