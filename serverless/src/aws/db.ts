/**
 * DynamoDB persistence for sessions and connections.
 *
 * - Sessions: single JSON document per session, versioned (`rev`) for
 *   optimistic locking — two racing Lambda invocations for the same session
 *   are retried by the handler instead of silently overwriting each other.
 * - Connections: connectionId → {sessionId, player} so $disconnect can find
 *   the affected session.
 * - Both tables carry `expireAt` (DynamoDB TTL): idle sessions are reaped
 *   server-side, nothing else needs to run.
 */

import { ConditionalCheckFailedException } from "@aws-sdk/client-dynamodb"
import type { DynamoDBClient } from "@aws-sdk/client-dynamodb"
import {
  DynamoDBDocumentClient,
  GetCommand,
  PutCommand,
  UpdateCommand,
  DeleteCommand,
} from "@aws-sdk/lib-dynamodb"
import type { Session } from "../engine/types.ts"

export interface ConnectionBinding {
  sessionId: string
  player: 1 | 2
}

interface SessionItem {
  sessionId: string
  doc: Session
  rev: number
  expireAt: number
}

interface ConnectionItem {
  connectionId: string
  sessionId: string
  player: 1 | 2
  expireAt: number
}

export class SessionStore {
  private readonly client: DynamoDBDocumentClient
  constructor(
    private readonly tableName: string,
    dynamo: DynamoDBClient,
  ) {
    this.client = DynamoDBDocumentClient.from(dynamo)
  }

  async get(sessionId: string): Promise<{ session: Session; rev: number } | null> {
    const res = await this.client.send(
      // strongly consistent: protocol messages are sequential per player but
      // arrive as concurrent Lambda invocations — a stale read would lose the
      // optimistic-lock race and drop the message
      new GetCommand({ TableName: this.tableName, Key: { sessionId }, ConsistentRead: true }),
    )
    const item = res.Item as SessionItem | undefined
    return item ? { session: item.doc, rev: item.rev } : null
  }

  /**
   * Create a new session — fails if the id already exists (collision retry).
   */
  async create(session: Session, expireAt: number): Promise<boolean> {
    try {
      await this.client.send(
        new PutCommand({
          TableName: this.tableName,
          Item: {
            sessionId: session.sessionId,
            doc: session,
            rev: 1,
            expireAt: Math.floor(expireAt / 1000),
          },
          ConditionExpression: "attribute_not_exists(sessionId)",
        }),
      )
      return true
    } catch (e) {
      if (e instanceof ConditionalCheckFailedException) return false
      throw e
    }
  }

  /**
   * Persist a session with optimistic locking on `rev`. Returns false when
   * another invocation won the race — the caller reloads and retries.
   */
  async save(session: Session, expectedRev: number, expireAt: number): Promise<boolean> {
    try {
      await this.client.send(
        new UpdateCommand({
          TableName: this.tableName,
          Key: { sessionId: session.sessionId },
          UpdateExpression: "SET doc = :doc, rev = rev + :one, expireAt = :ttl",
          ConditionExpression: "rev = :rev",
          ExpressionAttributeValues: {
            ":doc": session,
            ":one": 1,
            ":rev": expectedRev,
            ":ttl": Math.floor(expireAt / 1000),
          },
        }),
      )
      return true
    } catch (e) {
      if (e instanceof ConditionalCheckFailedException) return false
      throw e
    }
  }
}

export class ConnectionStore {
  private readonly client: DynamoDBDocumentClient
  constructor(
    private readonly tableName: string,
    dynamo: DynamoDBClient,
  ) {
    this.client = DynamoDBDocumentClient.from(dynamo)
  }

  async get(connectionId: string): Promise<ConnectionBinding | null> {
    const res = await this.client.send(
      new GetCommand({ TableName: this.tableName, Key: { connectionId }, ConsistentRead: true }),
    )
    const item = res.Item as ConnectionItem | undefined
    return item ? { sessionId: item.sessionId, player: item.player } : null
  }

  async put(connectionId: string, binding: ConnectionBinding, expireAt: number): Promise<void> {
    await this.client.send(
      new PutCommand({
        TableName: this.tableName,
        Item: {
          connectionId,
          sessionId: binding.sessionId,
          player: binding.player,
          expireAt: Math.floor(expireAt / 1000),
        },
      }),
    )
  }

  async delete(connectionId: string): Promise<void> {
    await this.client.send(new DeleteCommand({ TableName: this.tableName, Key: { connectionId } }))
  }
}
