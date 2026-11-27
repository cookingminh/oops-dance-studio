import { fileURLToPath, URL } from 'node:url'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// The About page reads the crew's newest YouTube videos through this site, because YouTube's feed sends
// no CORS headers (src/services/youtubeFeed.js). vercel.json does the same once deployed.
const youtubeFeed = {
  '/youtube-feed': {
    target: 'https://www.youtube.com',
    changeOrigin: true,
    rewrite: (path) => path.replace(/^\/youtube-feed\/([\w-]+).*$/, '/feeds/videos.xml?playlist_id=$1'),
  },
}

// https://vitejs.dev/config/
export default defineConfig({
  plugins: [react()],
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  server: {
    // Must match auth.site_url / additional_redirect_urls in supabase/config.toml.
    port: 5173,
    strictPort: true,
    proxy: youtubeFeed,
  },
  preview: {
    proxy: youtubeFeed,
  },
  // The chat's Markdown renderer loads on demand (ui/chat-markdown): bundle its libraries when the dev server starts,
  // not when the first assistant reply arrives (that would reload the page and close the chat).
  optimizeDeps: {
    include: ['react-markdown', 'remark-gfm', 'remark-breaks'],
  },
  build: {
    rollupOptions: {
      output: {
        // Long-lived vendor chunks that change less often than app code.
        manualChunks: {
          react: ['react', 'react-dom', 'react-router-dom'],
          nextui: ['@nextui-org/react', 'framer-motion'],
          supabase: ['@supabase/supabase-js'],
          charts: ['chart.js', 'react-chartjs-2'],
        },
      },
    },
  },
})
