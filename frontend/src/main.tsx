import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { WagmiProvider } from 'wagmi'
import App from './App.tsx'
import { MarketProvider } from './config/market.tsx'
import { config } from './config/wagmi.ts'
import './index.css'

const queryClient = new QueryClient()

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <WagmiProvider config={config}>
      <QueryClientProvider client={queryClient}>
        <MarketProvider>
          <App />
        </MarketProvider>
      </QueryClientProvider>
    </WagmiProvider>
  </StrictMode>,
)
