import * as cdk from "aws-cdk-lib"

/**
 * Pixel Blaster Online — serverless multiplayer stack.
 *
 * - API Gateway WebSocket + one TypeScript Lambda (thin rules-engine adapter)
 * - DynamoDB: Sessions (TTL-reaped) + Connections
 * - S3 + CloudFront hosting for the browser build of the game
 */
import { PixelBlasterStack } from "../lib/pixel-blaster-stack.ts"

const app = new cdk.App()
new PixelBlasterStack(app, "PixelBlasterStack", {
  env: {
    account: process.env.CDK_DEFAULT_ACCOUNT,
    region: process.env.CDK_DEFAULT_REGION,
  },
})
