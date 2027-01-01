export type JsonPrimitive = string | number | boolean | null;
export type JsonValue = JsonPrimitive | JsonObject | JsonValue[];
export interface JsonObject {
  [key: string]: JsonValue;
}

export interface NativeTextPart {
  type: 'text';
  text: string;
}

export interface NativeThinkingPart {
  type: 'thinking';
  thinking: string;
}

export interface NativeToolCallPart {
  type: 'toolCall';
  id: string;
  name: string;
  arguments: Record<string, any>;
}

export type NativeContentPart = NativeTextPart | NativeThinkingPart | NativeToolCallPart;

export interface NativeUserMessage {
  role: 'user';
  text: string;
}

export interface NativeAssistantMessage {
  role: 'assistant';
  content: NativeContentPart[];
}

export interface NativeToolResultMessage {
  role: 'toolResult';
  toolCallId?: string;
  toolName: string;
  text: string;
  isError?: boolean;
}

export type NativeMessage = NativeUserMessage | NativeAssistantMessage | NativeToolResultMessage;

export interface NativeToolDefinition {
  name: string;
  description?: string;
  parameters: {
    type?: string;
    properties?: Record<string, any>;
    required?: string[];
    additionalProperties?: boolean;
    [key: string]: any;
  };
}

export interface NativeModelRequest {
  withholdPreview?: boolean;
  instructions: string;
  tools: NativeToolDefinition[];
  messages: NativeMessage[];
  reasoning?: string;
  reasoningBudget?: number;
  toolChoice?: 'auto' | 'none' | 'required';
  temperature?: number;
  maxTokens?: number;
  contextWindow?: number;
  responseSchema?: Record<string, any>;
  backend?: string;
  modelId?: string;
  sessionId?: string;
  pairedRecipient?: string;
  frontier?: boolean;
}

export interface McpObservedEvidence {
  eventKeys?: string[];
  selectionKeys?: string[];
  toolNames?: string[];
}

export interface NativeModelResult {
  content: NativeContentPart[];
  mcpObserved?: McpObservedEvidence;
}

export interface NativePreviewOrigin {
  conversation: string;
  input: string;
}

export type NativeGenerateFn = (request: NativeModelRequest, signal?: AbortSignal, origin?: NativePreviewOrigin) => Promise<NativeModelResult>;

export type NativeToolInvoker = (
  request: { name: string; arguments: Record<string, any>; operationId?: string; deviceEvidenceOnly?: boolean },
  signal?: AbortSignal,
) => Promise<any>;

export interface MailThreadChoice {
  key: string;
  detail: string;
}

export interface MailThreadMessage {
  sender: string;
  sent: string;
  text: string;
  coverage?: string;
  attachments?: string[];
}

export interface MailThreadAttachmentSummary {
  filename: string;
  mimeType: string;
  cached: boolean;
  extractable: boolean;
  sizeBytes?: number;
}

export interface MailThreadEvidence {
  matches: string[];
  choices?: MailThreadChoice[];
  messages: MailThreadMessage[];
  moreMessages?: boolean;
  hasMoreMessages?: boolean;
  totalMessages?: number;
  nextCursor?: string;
  pagination?: string;
  selectionKey?: string;
  attachments?: MailThreadAttachmentSummary[];
  threads?: Array<{
    subject: string;
    selectionKey: string;
    account?: string;
    date?: string;
    messages: MailThreadMessage[];
    moreMessages?: boolean;
    nextCursor?: string;
    attachments?: MailThreadAttachmentSummary[];
  }>;
  totalMatchingThreads?: number;
  hasMoreThreads?: boolean;
}

export interface MailAttachmentEvidence {
  matches: string[];
  choices?: MailThreadChoice[];
  selectionKey?: string;
  attachments: Array<{
    filename: string;
    mimeType: string;
    status: string;
    text?: string;
    coverage: string;
    sender: string;
    sent: string;
    subject: string;
  }>;
  coverageNote?: string;
}

export interface WorkspaceSearchResult {
  id: string;
  title: string;
  detail: string;
  section: string;
}

export interface WorkspaceAction {
  id?: string;
  kind:
    | 'meal'
    | 'mealUpdate'
    | 'event'
    | 'eventUpdate'
    | 'eventCancel'
    | 'eventRsvp'
    | 'mailDraft'
    | 'mailTriage'
    | 'whatsAppDraft'
    | 'whatsAppTriage'
    | 'task'
    | 'taskUpdate'
    | 'note'
    | 'noteUpdate'
    | 'alarm'
    | 'routineAction'
    | 'takenLog'
    | 'search'
    | 'navigation'
    | string;
  title?: string;
  section?: string;
  query?: string;
  results?: WorkspaceSearchResult[];
  hasMoreResults?: boolean | null;
  nextCursor?: string | null;
  searchedRemote?: boolean | null;
  sourceRequest?: string;
  saved?: boolean;
  [key: string]: any;
}
