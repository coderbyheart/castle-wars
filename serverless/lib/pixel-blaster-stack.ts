import * as cdk from "aws-cdk-lib"
import type { Construct } from "constructs"
import * as apigwv2 from "aws-cdk-lib/aws-apigatewayv2"
import { WebSocketLambdaIntegration } from "aws-cdk-lib/aws-apigatewayv2-integrations"
import * as dynamodb from "aws-cdk-lib/aws-dynamodb"
import { NodejsFunction } from "aws-cdk-lib/aws-lambda-nodejs"
import * as lambda from "aws-cdk-lib/aws-lambda"
import * as logs from "aws-cdk-lib/aws-logs"
import * as iam from "aws-cdk-lib/aws-iam"
import * as s3 from "aws-cdk-lib/aws-s3"
import * as cloudfront from "aws-cdk-lib/aws-cloudfront"
import * as origins from "aws-cdk-lib/aws-cloudfront-origins"
import * as path from "node:path"

/**
 * 100 % serverless resources for the online game (see ../PROTOCOL.md).
 * Deploy with `npm run deploy` (scripts/deploy.sh also uploads the web build).
 */
export class PixelBlasterStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props: cdk.StackProps = {}) {
    super(scope, id, props)

    // ---- DynamoDB: sessions + connections -----------------------------------
    const sessionsTable = new dynamodb.Table(this, "Sessions", {
      partitionKey: { name: "sessionId", type: dynamodb.AttributeType.STRING },
      billingMode: dynamodb.BillingMode.PAY_PER_REQUEST,
      deletionProtection: false,
      pointInTimeRecovery: true,
    })
    ;(sessionsTable.node.defaultChild as dynamodb.CfnTable).timeToLiveSpecification = {
      attributeName: "expireAt",
      enabled: true,
    }

    const connectionsTable = new dynamodb.Table(this, "Connections", {
      partitionKey: { name: "connectionId", type: dynamodb.AttributeType.STRING },
      billingMode: dynamodb.BillingMode.PAY_PER_REQUEST,
    })
    ;(connectionsTable.node.defaultChild as dynamodb.CfnTable).timeToLiveSpecification = {
      attributeName: "expireAt",
      enabled: true,
    }

    // ---- the one Lambda behind every route -----------------------------------
    const socketLogGroup = new logs.LogGroup(this, "SocketHandlerLogs", {
      retention: logs.RetentionDays.ONE_MONTH,
      removalPolicy: cdk.RemovalPolicy.DESTROY,
    })
    const socketLambda = new NodejsFunction(this, "SocketHandler", {
      // Node 26 runs TypeScript natively (ESM) — import.meta.dirname replaces __dirname
      entry: path.join(import.meta.dirname, "..", "src", "handlers", "socket.ts"),
      handler: "handler",
      runtime: lambda.Runtime.NODEJS_LATEST,
      memorySize: 256,
      timeout: cdk.Duration.seconds(10),
      logGroup: socketLogGroup,
      environment: {
        SESSIONS_TABLE: sessionsTable.tableName,
        CONNECTIONS_TABLE: connectionsTable.tableName,
      },
      bundling: {
        // the Lambda Node runtime provides the AWS SDK v3 clients
        externalModules: ["@aws-sdk/*"],
        minify: true,
        sourceMap: true,
      },
    })
    sessionsTable.grantReadWriteData(socketLambda)
    connectionsTable.grantReadWriteData(socketLambda)

    // ---- WebSocket API --------------------------------------------------------
    const socketIntegration = new WebSocketLambdaIntegration("SocketIntegration", socketLambda)
    const api = new apigwv2.WebSocketApi(this, "GameWebSocketApi", {
      description: "Pixel Blaster online multiplayer gaming protocol (see PROTOCOL.md)",
      connectRouteOptions: { integration: socketIntegration },
      disconnectRouteOptions: { integration: socketIntegration },
      defaultRouteOptions: { integration: socketIntegration },
    })
    const stage = new apigwv2.WebSocketStage(this, "GameStage", {
      webSocketApi: api,
      stageName: "prod",
      autoDeploy: true,
    })

    // allow the Lambda to post back to any connection of this API
    socketLambda.addToRolePolicy(
      new iam.PolicyStatement({
        actions: ["execute-api:ManageConnections"],
        resources: [
          cdk.Stack.of(this).formatArn({
            service: "execute-api",
            resource: `${api.apiId}/*/POST/@connections/*`,
          }),
        ],
      }),
    )

    // ---- static web hosting (browser build) -----------------------------------
    const webBucket = new s3.Bucket(this, "WebBucket", {
      blockPublicAccess: s3.BlockPublicAccess.BLOCK_ALL,
      encryption: s3.BucketEncryption.S3_MANAGED,
      enforceSSL: true,
      autoDeleteObjects: false,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    })
    const distribution = new cloudfront.Distribution(this, "WebDistribution", {
      defaultRootObject: "index.html",
      defaultBehavior: {
        origin: origins.S3BucketOrigin.withOriginAccessControl(webBucket),
        viewerProtocolPolicy: cloudfront.ViewerProtocolPolicy.REDIRECT_TO_HTTPS,
        compress: true,
      },
      priceClass: cloudfront.PriceClass.PRICE_CLASS_100,
      errorResponses: [
        { httpStatus: 403, responseHttpStatus: 404, responsePagePath: "/index.html" },
        { httpStatus: 404, responseHttpStatus: 404, responsePagePath: "/index.html" },
      ],
    })

    // ---- outputs ----------------------------------------------------------------
    new cdk.CfnOutput(this, "WebSocketUrl", {
      value: stage.url,
      description: "wss:// URL the game clients connect to",
    })
    new cdk.CfnOutput(this, "WebUrl", {
      value: `https://${distribution.distributionDomainName}`,
      description: "URL of the browser build (upload with scripts/deploy.sh)",
    })
    new cdk.CfnOutput(this, "WebBucketName", {
      value: webBucket.bucketName,
      description: "S3 bucket to sync the Godot web export into",
    })
    new cdk.CfnOutput(this, "DistributionId", {
      value: distribution.distributionId,
      description: "CloudFront distribution to invalidate after a web upload",
    })
  }
}
