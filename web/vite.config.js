import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// Der Build landet direkt im Backend (app/static), damit FastAPI die SPA unter "/" ausliefert.
// `base: './'` hält die Assets relativ – funktioniert auch hinter einem Reverse-Proxy-Unterpfad.
export default defineConfig({
  base: './',
  plugins: [react()],
  build: {
    outDir: '../app/static',
    emptyOutDir: true,
  },
  server: {
    proxy: {
      '/api': 'http://127.0.0.1:8784',
      '/health': 'http://127.0.0.1:8784',
    },
  },
});
