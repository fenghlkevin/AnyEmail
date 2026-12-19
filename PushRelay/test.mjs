import assert from 'node:assert/strict'
import { generateKeyPairSync, randomUUID } from 'node:crypto'
import { Readable } from 'node:stream'
import { advance, notification, provider, registration } from './relay.mjs'

const route = randomUUID(), token = 'ab'.repeat(32), code = 'x'.repeat(40)
const state = { devices: {} }
const save = () => {}
const handler = registration([{ code, state }], save)
async function call(method, bearer, device) {
  const req = Object.assign(Readable.from([JSON.stringify({ route, token: device })]), {
    url: '/v1/device', method, headers: { authorization: 'Bearer ' + bearer }
  })
  let status
  await handler(req, { writeHead(s) { status = s }, end() {} })
  return status
}
assert.equal(await call('PUT', 'wrong', token), 401)
assert.equal(await call('PUT', code, 'bad'), 400)
assert.equal(await call('PUT', code, 'cd'.repeat(32)), 204)
assert.equal(await call('PUT', code, token), 204)
assert.deepEqual(state.devices, { [route]: token })
const deliveries = []
const send = async (id, value) => { deliveries.push(value); return true }
for (const n of [[1, 32], [1, 32], [1, 33], [2, 90]]) await advance(state, n, send, save)
assert.deepEqual(deliveries, [token])
state.devices.other = 'retry'
await assert.rejects(advance(state, [2, 91], async (id, value) => {
  if (id === 'other') throw new Error('temporary failure')
  return send(id, value)
}, save))
await advance(state, [2, 91], async (id, value) => { await send(id, value); return false }, save)
assert.deepEqual(deliveries, [token, token, 'retry'])
assert.equal(state.devices.other, undefined)
const key = generateKeyPairSync('ec', { namedCurve: 'prime256v1' }).privateKey
const jwt = provider({ keyId: 'fake', teamId: 'test' }, key)
assert.equal(jwt(), jwt())
const {headers, body} = notification('test.app', route, token, jwt())
assert.equal(headers['apns-push-type'], 'alert')
assert.equal(JSON.parse(body).aps['content-available'], 1)
assert.equal(JSON.parse(body).anyemail, route)
assert.equal(await call('DELETE', code, ''), 204)
assert.deepEqual(state.devices, {})
console.log('Relay registration, rotation, retry, APNs request and removal passed')
