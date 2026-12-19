import { createServer } from 'node:http'
import { connect } from 'node:http2'
import { createPrivateKey, sign, timingSafeEqual } from 'node:crypto'
import { readFileSync, writeFileSync, renameSync, existsSync } from 'node:fs'
import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { fileURLToPath, pathToFileURL } from 'node:url'

const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')
export function provider(config, key) {
  let issued = 0, jwt
  return () => {
    const now = Math.floor(Date.now() / 1000)
    if (!jwt || now - issued >= 2400) {
      const input = encode({ alg: 'ES256', kid: config.keyId }) + '.' + encode({ iss: config.teamId, iat: now })
      const sig = sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' })
      jwt = input + '.' + sig.toString('base64url')
      issued = now
    }
    return jwt
  }
}

export function notification(topic, route, token, jwt) {
  return {
    headers: {
      ':method': 'POST', ':path': '/3/device/' + token, authorization: 'bearer ' + jwt,
      'apns-topic': topic, 'apns-push-type': 'alert', 'apns-priority': '10',
      'apns-collapse-id': route, 'apns-expiration': String(Math.floor(Date.now() / 1000) + 3600)
    },
    body: JSON.stringify({ aps: { alert: { title: 'AnyEmail', body: '你有新邮件' },
      sound: 'default', 'content-available': 1 }, anyemail: route })
  }
}

function apns(config) {
  const jwt = provider(config, createPrivateKey(readFileSync(config.keyFile)))
  const host = config.production === true ? 'api.push.apple.com' : 'api.sandbox.push.apple.com'
  let client
  return (route, token) => new Promise((resolve, reject) => {
    if (!client || client.closed || client.destroyed) {
      const session = connect('https://' + host)
      session.on('error', () => session.destroy())
      session.on('goaway', () => session.close())
      client = session
    }
    const { headers, body } = notification(config.topic, route, token, jwt())
    const req = client.request(headers)
    let status, response = ''
    const timer = setTimeout(() => { req.destroy(); reject(new Error('timeout')) }, 15000)
    req.on('response', h => { status = h[':status'] })
    req.on('data', chunk => { response += chunk })
    req.on('error', reject)
    req.on('close', () => { clearTimeout(timer); if (!status) reject(new Error('closed')) })
    req.on('end', () => {
      if (status === 200) resolve(true)
      else if (status === 410 || (status === 400 && response.includes('BadDeviceToken'))) resolve(false)
      else reject(new Error('APNs ' + status))
    })
    req.end(body)
  })
}

export function registration(accounts, save) {
  return async (req, res) => {
    const end = status => { res.writeHead(status); res.end() }
    try {
      if (req.url !== '/v1/device' || !['PUT', 'DELETE'].includes(req.method)) return end(404)
      const auth = Buffer.from(req.headers.authorization ?? '')
      const account = accounts.find(a => {
        const expected = Buffer.from('Bearer ' + a.code)
        return auth.length === expected.length && timingSafeEqual(auth, expected)
      })
      if (!account) return end(401)
      let body = ''
      for await (const chunk of req) {
        body += chunk
        if (body.length > 2048) return end(413)
      }
      const { route, token } = JSON.parse(body)
      if (typeof route !== 'string' || !/^[0-9a-f-]{36}$/i.test(route)) return end(400)
      const devices = account.state.devices
      if (req.method === 'DELETE') delete devices[route]
      else {
        if (typeof token !== 'string' || !/^(?:[a-f0-9]{2}){16,256}$/i.test(token)) return end(400)
        for (const [id, old] of Object.entries(devices)) if (old === token) delete devices[id]
        if (!devices[route] && Object.keys(devices).length >= 32) return end(409)
        devices[route] = token
      }
      save()
      end(204)
    } catch { end(400) }
  }
}

export async function advance(state, next, send, save) {
  const previous = state.cursor
  if (previous && previous[0] === next[0] && next[1] > previous[1]) {
    const batch = next.join(':')
    state.delivered ??= {}
    let failed = false
    for (const [route, token] of Object.entries(state.devices)) {
      if (state.devices[route] !== token) continue
      if (state.delivered[route] === batch) continue
      try {
        const accepted = await send(route, token)
        if (accepted) state.delivered[route] = batch
        else if (state.devices[route] === token) delete state.devices[route]
        save()
      } catch { failed = true }
    }
    if (failed) throw new Error('retry')
    delete state.delivered
  }
  state.cursor = next
  save()
}

function monitor(account, send, save, python) {
  const proc = spawn(python, [fileURLToPath(new URL('./watch.py', import.meta.url))],
    { stdio: ['pipe', 'pipe', 'inherit'] })
  const { host, port, email, passwordFile } = account
  const stop = () => proc.kill()
  process.on('exit', stop)
  proc.once('close', () => process.off('exit', stop))
  proc.stdin.on('error', () => {})
  proc.stdin.end(JSON.stringify({ host, port, email, passwordFile }))
  let chain = Promise.resolve()
  createInterface({ input: proc.stdout }).on('line', line => {
    const next = JSON.parse(line)
    chain = chain.then(async () => {
      for (let attempt = 0; attempt < 4; attempt++) {
        try { await advance(account.state, next, send, save); return }
        catch {
          console.error('APNs delivery failed; check provider configuration')
          await new Promise(done => setTimeout(done, 2000 * 2 ** attempt))
        }
      }
    })
  })
  proc.on('error', () => console.error('Cannot start Python IMAP watcher'))
  proc.once('close', () => setTimeout(() => monitor(account, send, save, python), 10000))
}

function main(path) {
  process.umask(0o077)
  process.on('SIGTERM', () => process.exit(0))
  process.on('SIGINT', () => process.exit(0))
  const config = JSON.parse(readFileSync(path))
  const file = config.stateFile
  const state = existsSync(file) ? JSON.parse(readFileSync(file)) : {}
  const save = () => {
    writeFileSync(file + '.tmp', JSON.stringify(state), { mode: 0o600 })
    renameSync(file + '.tmp', file)
  }
  const send = apns(config)
  const codes = new Set(), ids = new Set()
  for (const account of config.accounts) {
    account.code = readFileSync(account.codeFile, 'utf8').trim()
    if (!/^[A-Za-z0-9_-]{32,}$/.test(account.code) || codes.has(account.code) ||
      !/^[a-zA-Z0-9-]{1,64}$/.test(account.id) || ids.has(account.id) || account.id in Object.prototype)
      throw new Error('Invalid or repeated account id / pairing code')
    codes.add(account.code); ids.add(account.id)
    account.state = state[account.id] ??= { devices: {} }
    if (account.state.email && account.state.email !== account.email) throw new Error('Choose a new account id')
    account.state.email = account.email
    monitor(account, send, save, config.python ?? 'python3')
  }
  save()
  createServer({ requestTimeout: 15000 }, registration(config.accounts, save))
    .listen(config.port ?? 8787, '127.0.0.1')
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main(process.argv[2])
