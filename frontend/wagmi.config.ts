import { defineConfig } from '@wagmi/cli'
import { foundry, react } from '@wagmi/cli/plugins'

/**
 * Generates typed ABIs (and React hooks) from the Foundry build in ../contracts.
 * Run `pnpm codegen` after `forge build` (the root `pnpm build` does both).
 */
export default defineConfig({
  out: 'src/generated/contracts.ts',
  plugins: [
    foundry({
      project: '../contracts',
      forge: { build: false },
      // Only our own contracts; dependency artifacts (Panoptic, v4, OZ, ...) are excluded.
      include: ['ProtectedBuyRouter.sol/**', 'SwapAdapterV4Direct.sol/**', 'IProtectedBuyRouter.sol/**'],
    }),
    react(),
  ],
})
