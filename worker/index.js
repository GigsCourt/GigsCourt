// worker/index.js
// Worker entry for GigsCourt (Cloudflare Workers with Static Assets).
// Handles /api/* routes; static assets handle everything else.

const TOKEN_URL = 'https://oauth2.googleapis.com/token'
const SCOPE = 'https://www.googleapis.com/auth/identitytoolkit'

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function b64url(bytes) {
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes)
  let binary = ''
  for (let i = 0; i < arr.length; i++) binary += String.fromCharCode(arr[i])
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

function b64urlText(text) {
  return b64url(new TextEncoder().encode(text))
}

async function getGoogleAccessToken(serviceAccount) {
  const now = Math.floor(Date.now() / 1000)
  const header = b64urlText(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))
  const payload = b64urlText(JSON.stringify({
    iss: serviceAccount.client_email,
    scope: SCOPE,
    aud: TOKEN_URL,
    iat: now,
    exp: now + 3600,
  }))
  const unsigned = `${header}.${payload}`

  const pem = serviceAccount.private_key
    .replace('-----BEGIN PRIVATE KEY-----', '')
    .replace('-----END PRIVATE KEY-----', '')
    .replace(/\s+/g, '')
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0))

  const key = await crypto.subtle.importKey(
    'pkcs8',
    der.buffer,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  )
  const sig = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    key,
    new TextEncoder().encode(unsigned),
  )
  const assertion = `${unsigned}.${b64url(new Uint8Array(sig))}`

  const res = await fetch(TOKEN_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  })
  if (!res.ok) {
    throw new Error(`google token exchange ${res.status}: ${await res.text()}`)
  }
  const data = await res.json()
  return data.access_token
}

async function lookupUser(idToken, apiKey) {
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${encodeURIComponent(apiKey)}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ idToken }),
    },
  )
  const data = await res.json().catch(() => ({}))
  if (!res.ok) throw new Error(`lookup ${res.status}: ${JSON.stringify(data)}`)
  const user = data.users && data.users[0]
  if (!user) throw new Error('lookup returned no user')
  return user
}

async function setCustomClaims(projectId, localId, claims, accessToken) {
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/projects/${projectId}/accounts:update`,
    {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${accessToken}`,
      },
      body: JSON.stringify({
        localId,
        customAttributes: JSON.stringify(claims),
      }),
    },
  )
  if (!res.ok) {
    throw new Error(`set claims ${res.status}: ${await res.text()}`)
  }
}

async function handleEnsureRole(request, env) {
  try {
    const authz = request.headers.get('Authorization') || ''
    const idToken = authz.startsWith('Bearer ') ? authz.slice(7) : ''
    if (!idToken) return json({ error: 'missing_token' }, 401)
    if (!env.FIREBASE_SERVICE_ACCOUNT_JSON || !env.FIREBASE_API_KEY) {
      return json({ error: 'server_not_configured' }, 500)
    }

    const serviceAccount = JSON.parse(env.FIREBASE_SERVICE_ACCOUNT_JSON)

    let user
    try {
      user = await lookupUser(idToken, env.FIREBASE_API_KEY)
    } catch {
      return json({ error: 'invalid_token' }, 401)
    }

    let existing = {}
    if (user.customAttributes) {
      try { existing = JSON.parse(user.customAttributes) } catch { existing = {} }
    }

    if (existing.role === 'authenticated') {
      return json({ ok: true, updated: false })
    }

    const claims = { ...existing, role: 'authenticated' }
    const accessToken = await getGoogleAccessToken(serviceAccount)
    await setCustomClaims(serviceAccount.project_id, user.localId, claims, accessToken)

    return json({ ok: true, updated: true })
  } catch (err) {
    return json({ error: String((err && err.message) || err) }, 500)
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url)
    if (url.pathname === '/api/ensure-role') {
      if (request.method !== 'POST') return json({ error: 'method_not_allowed' }, 405)
      return handleEnsureRole(request, env)
    }
    return json({ error: 'not_found' }, 404)
  },
}
