import { Elysia } from 'elysia'

const health = new Response('{"ok":true}\n', {
    headers: { 'Content-Type': 'application/json' }
})

new Elysia()
    .get('/health', health)
    .get('/', health.clone())
    .listen({ hostname: '127.0.0.1', port: Number(process.argv[2]) })
