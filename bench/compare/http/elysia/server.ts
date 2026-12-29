import { Elysia } from 'elysia'

const fast = process.argv[3] === 'http_fast'
const response = new Response(fast ? '{"message":"Hello, World!"}' : '{"ok":true}\n', {
    headers: { 'Content-Type': 'application/json' }
})

new Elysia()
    .get(fast ? '/json' : '/health', response)
    .get('/', response.clone())
    .listen({ hostname: '127.0.0.1', port: Number(process.argv[2]) })
