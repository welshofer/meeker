// Core domain types shared across the Meeker Cloud Run backend and mirrored in MeekerCore (Swift).

export type AutonomyMode = "manual" | "consent" | "auto";
export type LiveThinkingLevel = "MINIMAL" | "LOW" | "MEDIUM" | "HIGH";
export type ReportStyle = "editorial" | "consulting" | "academic" | "technical" | "minimalist" | "tufte";
export type EditorialVoice = "briefer" | "operator" | "analyst" | "scholar" | "narrator";
export type SlideDeckMode = "executive" | "strategy" | "keynote" | "technical";
export type RequestedArtifactKind =
  | "research"
  | "whitepaper"
  | "slides"
  | "sheet"
  | "infographic"
  | "video"
  | "parallax_story"
  | "tutorial"
  | "study_deck"
  | "interactive_explainer"
  | "knowledge_map"
  | "practice_exam"
  | "decision_matrix";
export type KnowledgeMapMode = "concept_prerequisite" | "causal_argument";
export type PracticeExamMode = "quiz" | "midterm" | "final" | "clinical_practical";
export type PracticeExamQuestionKind = "mcq" | "numeric_symbolic" | "balanced_equation" | "short_answer" | "free_response_ink" | "clinical_vignette";
export type PracticeExamErrorCategory = "conceptual" | "calculation" | "sig_fig" | "misread";
export type DecisionCriterionDirection = "higher_better" | "lower_better" | "pass_fail";
export type ExplainerDomainKind =
  | "auto"
  | "climate"
  | "compensation"
  | "population"
  | "pricing"
  | "math"
  | "physics"
  | "chemistry"
  | "finance"
  | "systems";
export type TutorialSubject = "auto" | "math" | "chemistry" | "stem" | "coding" | "emergency_care" | "film_media" | "humanities";
export type TutorialCoachingMode = "tutor" | "self_study";
export type TutorialDrillMode = "socratic" | "scenario_checkoff";
export type TutorialPdfEngine = "xelatex" | "html";
export type InfographicOrientation = "portrait" | "landscape";
export type InfographicRenderMode = "hybrid_vector" | "illustrated";
export type InfographicFormat = "portrait" | "landscape" | "carousel" | "print_sheet";
export type VideoProductionMode = "explainer" | "parallax" | "cinematic";
export type VideoAspectRatio = "landscape" | "portrait";
export type VideoNarrationFormat = "two_host" | "narrator";
export type VisualThemeCategory = "executive" | "editorial" | "technical" | "illustrated" | "dark";
export type AudioProductionFormat = "audiobook" | "podcast" | "immersive";
export type ImmersivePodcastSettings = import("./services/immersive-podcast").ImmersivePodcastSettings;
export type PodcastStyle =
  | "educational"
  | "conversational"
  | "interview"
  | "storytelling"
  | "debate"
  | "newscast";
export type SlideCritiquePreset =
  | "counter_narrative"
  | "throughline"
  | "belief_shift"
  | "cold_open"
  | "timing";

export interface BrandKit {
  enabled: boolean;
  brandName: string;
  primaryHex: string;
  secondaryHex: string;
  canvasHex?: string;
  /** Optional sanitized small data URL (image/png or image/jpeg, <= 180 KB decoded). */
  logoDataUrl?: string;
  defaultDeckMode?: SlideDeckMode;
  fontPreset?: string;
}

export interface ReportShareLink {
  token: string;
  userId: string;
  reportId: string;
  createdAt: string;
  expiresAt: string;
  revoked: boolean;
  viewCount: number;
  includeSlidesLink: boolean;
  includeAudio: boolean;
  includeVideo?: boolean;
  includeParallaxStory?: boolean;
  includeTutorial?: boolean;
  includeStudyDeck?: boolean;
  includeExplainer?: boolean;
  includeInfographic?: boolean;
  includeKnowledgeMap?: boolean;
  includePracticeExam?: boolean;
  includeDecisionMatrix?: boolean;
  includeSheet?: boolean;
  includeDoc?: boolean;
  allowStudentSync?: boolean;
  shareUrl?: string;
}

export type UserSourceKind = "url" | "youtube" | "pdf" | "image" | "text" | "markdown" | "pptx" | "docx" | "audio";

export interface UserSourceAttachment {
  id: string;
  kind: UserSourceKind;
  title: string;
  url?: string;
  fileName?: string;
  mimeType?: string;
  summary: string;
  keyPoints?: string[];
  extractedExcerpt: string;
  wordCount: number;
  byteSize?: number;
  /** Asset blob ID storing the original uploaded image/PDF bytes for direct multimodal vision inspection. */
  blobAssetId?: string;
  addedAt: string;
}

export interface VideoChapter {
  index: number;
  title: string;
  kicker?: string;
  startSeconds: number;
  endSeconds: number;
}

export interface DevicePushRegistration {
  deviceId: string;
  userId: string;
  apnsToken?: string;
  fcmToken?: string;
  platform: "ios";
  environment: "sandbox" | "production";
  timeZone: string;
  morningBriefingEnabled: boolean;
  morningBriefingHour: number;
  morningBriefingMinute: number;
  lastBriefingDateYmd?: string;
  updatedAt: string;
}

export interface MeetingSegmentRecord {
  id: string;
  chunkIndex: number;
  speakerId: string;
  speakerLabel: string;
  startSeconds: number;
  endSeconds: number;
  text: string;
  createdAt: string;
}

export interface MeetingSessionRecord {
  id: string;
  userId: string;
  title: string;
  status: "recording" | "finalized";
  speakerNames: Record<string, string>;
  segments: MeetingSegmentRecord[];
  decisions: string[];
  openQuestions: string[];
  actionItemIds: string[];
  minutesMarkdown?: string;
  sessionId?: string;
  reportId?: string;
  durationSeconds: number;
  createdAt: string;
  updatedAt: string;
}
export type WhitePaperAssetKind = "cover" | "chart" | "diagram" | "infographic" | "photo";
export type WhitePaperJobStatus =
  | "queued"
  | "planning"
  | "researching"
  | "writing"
  | "illustrating"
  | "packaging"
  | "completed"
  | "failed";

export type WhitePaperAudioStatus =
  | "queued"
  | "synthesizing"
  | "encoding"
  | "completed"
  | "failed";

export interface AudioTranscriptTurn {
  index: number;
  speaker: string;
  voiceName?: string;
  text: string;
  startMs: number;
  endMs: number;
  chapterIndex?: number;
  chapterTitle?: string;
}

export interface AudioChapter {
  index: number;
  title: string;
  startMs: number;
  endMs: number;
  turnStartIndex: number;
  turnEndIndex: number;
}

export interface AudioTranscriptPayload {
  variantId: string;
  format: AudioProductionFormat;
  title: string;
  durationSeconds: number;
  chapters: AudioChapter[];
  turns: AudioTranscriptTurn[];
  createdAt: string;
}

export interface AudioVariant {
  id: string;
  title: string;
  format: AudioProductionFormat;
  podcastStyle?: PodcastStyle;
  voiceName?: string;
  cohostVoiceName?: string;
  immersive?: ImmersivePodcastSettings;
  assetId: string;
  transcriptAssetId?: string;
  fileName?: string;
  mimeType?: string;
  durationSeconds: number;
  byteSize?: number;
  chapterCount?: number;
  turnCount?: number;
  chapters?: AudioChapter[];
  createdAt: string;
  updatedAt: string;
}

export type WhitePaperSlidesStatus =
  | "queued"
  | "planning"
  | "illustrating"
  | "building"
  | "completed"
  | "failed";

export type WhitePaperSheetStatus =
  | "queued"
  | "researching"
  | "structuring"
  | "building"
  | "completed"
  | "failed";

export type WhitePaperInfographicStatus =
  | "queued"
  | "researching"
  | "planning"
  | "rendering"
  | "completed"
  | "failed";

export type WhitePaperVideoStatus =
  | "queued"
  | "researching"
  | "scripting"
  | "illustrating"
  | "narrating"
  | "rendering"
  | "completed"
  | "failed";

export type ProjectOriginKind = "web_research" | "user_sources" | "hybrid";
export type WhitePaperLengthPreset = "brief" | "comprehensive";
export type WhitePaperVariantStatus = "queued" | "writing" | "completed" | "failed";

export interface WhitePaperVariant {
  id: string;
  title: string;
  subtitle?: string;
  abstract: string;
  style: ReportStyle;
  editorialVoice?: EditorialVoice;
  visualThemeId: string;
  visualThemeName: string;
  lengthPreset?: WhitePaperLengthPreset;
  wordCount: number;
  estimatedReadMinutes: number;
  markdownAssetId?: string;
  createdAt: string;
}

export type WhitePaperParallaxStoryStatus =
  | "queued"
  | "planning"
  | "rendering"
  | "completed"
  | "failed";

export type WhitePaperTutorialStatus =
  | "queued"
  | "analyzing"
  | "verifying"
  | "authoring"
  | "rendering"
  | "completed"
  | "failed";

export type WhitePaperStudyDeckStatus =
  | "queued"
  | "analyzing"
  | "generating"
  | "completed"
  | "failed";

export type WhitePaperExplainerStatus =
  | "queued"
  | "planning"
  | "verifying"
  | "rendering"
  | "completed"
  | "failed";

export interface InteractiveExplainerVariant {
  id: string;
  title: string;
  subtitle?: string;
  domain: Exclude<ExplainerDomainKind, "auto">;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  controlCount: number;
  visualCount: number;
  presetCount: number;
  specAssetId: string;
  htmlAssetId: string;
  thumbnailAssetId?: string;
  createdAt: string;
  updatedAt: string;
}

export type WhitePaperKnowledgeMapStatus =
  | "queued"
  | "extracting"
  | "layout"
  | "rendering"
  | "completed"
  | "failed";

export interface KnowledgeMapVariant {
  id: string;
  title: string;
  subtitle?: string;
  mode: KnowledgeMapMode;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  nodeCount: number;
  edgeCount: number;
  clusterCount: number;
  specAssetId: string;
  svgAssetId: string;
  htmlAssetId: string;
  thumbnailAssetId?: string;
  createdAt: string;
  updatedAt: string;
}

export type WhitePaperPracticeExamStatus =
  | "queued"
  | "authoring"
  | "rendering"
  | "completed"
  | "failed";

export interface PracticeExamVariant {
  id: string;
  title: string;
  subtitle?: string;
  mode: PracticeExamMode;
  subject: Exclude<TutorialSubject, "auto">;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  questionCount: number;
  timeLimitMinutes: number;
  totalPoints: number;
  passingPercent: number;
  attemptCount: number;
  lastScorePercent?: number;
  bestScorePercent?: number;
  specAssetId: string;
  packetAssetId: string;
  answerKeyAssetId: string;
  htmlAssetId: string;
  thumbnailAssetId?: string;
  attemptsAssetId?: string;
  createdAt: string;
  updatedAt: string;
}

export type WhitePaperDecisionMatrixStatus =
  | "queued"
  | "analyzing"
  | "rendering"
  | "completed"
  | "failed";

export interface DecisionMatrixVariant {
  id: string;
  title: string;
  subtitle?: string;
  decisionQuestion: string;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  optionCount: number;
  criterionCount: number;
  winnerName?: string;
  specAssetId: string;
  memoAssetId: string;
  htmlAssetId: string;
  thumbnailAssetId?: string;
  createdAt: string;
  updatedAt: string;
}

export type StudyCardKind = "qa" | "cloze" | "formula" | "scenario" | "multiple_choice" | "occlusion";
export type StudyCardRating = "again" | "hard" | "good" | "easy";

export interface StudyOcclusionMask {
  id: string;
  x: number;
  y: number;
  w: number;
  h: number;
  label: string;
}

export interface StudyCardProgress {
  easeFactor: number;
  intervalDays: number;
  repetitions: number;
  lapses: number;
  dueAt: string;
  lastReviewedAt?: string;
  lastRating?: StudyCardRating;
}

export interface StudyCardItem {
  id: string;
  kind: StudyCardKind;
  front: string;
  frontLatex?: string;
  back: string;
  backLatex?: string;
  hint?: string;
  choices?: string[];
  correctChoiceIndex?: number;
  explanation?: string;
  tag?: string;
  protocolStandard?: string;
  imageAssetId?: string;
  occlusionMasks?: StudyOcclusionMask[];
  progress: StudyCardProgress;
}

export interface StudyDeckVariant {
  id: string;
  title: string;
  subtitle?: string;
  subject: Exclude<TutorialSubject, "auto">;
  visualThemeId: string;
  visualThemeName: string;
  cardCount: number;
  dueCount: number;
  masteredCount: number;
  cardsAssetId: string;
  htmlAssetId?: string;
  thumbnailAssetId?: string;
  protocolStandard?: string;
  sourceSummary?: string;
  createdAt: string;
  updatedAt: string;
}

export interface SyllabusExamMilestone {
  title: string;
  date: string;
  kind: "exam" | "midterm" | "final" | "practical" | "quiz" | "project" | "deadline";
  weightPercent?: number;
  notes?: string;
}

export interface SyllabusImportResult {
  reportId: string;
  actionItemId?: string;
  courseName: string;
  courseCode?: string;
  instructor?: string;
  meetingSchedule?: string;
  gradeRule?: string;
  protocolStandard?: string;
  detectedSubject: Exclude<TutorialSubject, "auto">;
  examMilestones: SyllabusExamMilestone[];
  topics: string[];
  createdActionItemIds: string[];
  nextExamDate?: string;
  nextExamLabel?: string;
}

export interface CheckoffStepState {
  id: string;
  label: string;
  critical?: boolean;
  status: "pending" | "passed" | "missed" | "out_of_order";
  note?: string;
}

export interface LiveCheckoffSession {
  scenarioTitle: string;
  protocolStandard?: string;
  patientProfile?: string;
  timeLimitSeconds?: number;
  startedAt: string;
  steps: CheckoffStepState[];
  completed?: boolean;
  scorePercent?: number;
}

export type TutorialProblemMasteryStatus = "unreviewed" | "mastered" | "revisit" | "stuck";

export interface VisualQaRubric {
  faithfulness: number; // 0-25
  readability: number;  // 0-25
  layout: number;       // 0-25
  aesthetics: number;   // 0-25
}

export interface VisualQaSummary {
  score: number; // 0-100
  passed: boolean;
  rounds: number;
  archetypeId?: string;
  rubric?: VisualQaRubric;
  defects?: string[];
  engine?: string;
  auditedCount?: number;
  lowScoreCount?: number;
  auditedAt?: string;
}

export interface TutorialMathVerificationSummary {
  verified: boolean;
  engine: "python_sympy" | "algebraic_review" | "none";
  verifiedProblemCount: number;
  totalProblemCount: number;
  codeExecutionUsed: boolean;
  summary?: string;
}

export interface TutorialDiagramQaEntry {
  problemId: string;
  problemNumberLabel: string;
  diagramId: string;
  assetId?: string;
  title: string;
  archetypeId?: string;
  qa: VisualQaSummary;
}

export interface TutorialWeakSpotPoolSummary {
  variantWeakCount: number;
  projectWeakCount: number;
  subjectWeakCount: number;
  stuckCount: number;
  revisitCount: number;
}

export interface TutorialProblemProgressEntry {
  status: TutorialProblemMasteryStatus;
  note?: string;
  updatedAt: string;
}

export interface TutorialVariant {
  id: string;
  title: string;
  subtitle?: string;
  learnerName?: string;
  subject: Exclude<TutorialSubject, "auto">;
  coachingMode: TutorialCoachingMode;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  problemCount: number;
  plotCount: number;
  pageCount?: number;
  verifiedMath: boolean;
  mathQa?: TutorialMathVerificationSummary;
  visualQa?: VisualQaSummary;
  pdfEngine: TutorialPdfEngine;
  pdfAssetId?: string;
  worksheetPdfAssetId?: string;
  worksheetTexAssetId?: string;
  worksheetPageCount?: number;
  worksheetDriveUrl?: string;
  htmlAssetId: string;
  texAssetId?: string;
  jsonAssetId?: string;
  thumbnailAssetId?: string;
  driveUrl?: string;
  byteSize?: number;
  problemProgress?: Record<string, TutorialProblemProgressEntry>;
  isPracticeSet?: boolean;
  isWeakSpotDrill?: boolean;
  drillSourceSummary?: string;
  isCramSheet?: boolean;
  cramSourceCount?: number;
  audioWalkthroughAssetId?: string;
  audioWalkthroughDurationSeconds?: number;
  sourceVariantId?: string;
  createdAt: string;
}

export interface SheetVariant {
  id: string;
  sheetId?: string;
  sheetUrl?: string;
  folderUrl?: string;
  title: string;
  style: ReportStyle;
  visualThemeId?: string;
  visualThemeName?: string;
  tabCount: number;
  rowCount: number;
  specAssetId?: string;
  xlsxAssetId?: string;
  htmlAssetId?: string;
  syncedToGoogleSheets?: boolean;
  createdAt: string;
}

export interface ParallaxStorySceneMeta {
  id: string;
  index: number;
  kicker: string;
  title: string;
  subtitle?: string;
  body: string;
  copyPosition: "cover-sandwiched" | "left" | "right" | "top-center";
  inkTone: "light" | "dark";
  accentHex: string;
  stats?: Array<{ value: string; label: string }>;
  sceneAssetId: string;
  midAssetId?: string;
  nearAssetId?: string;
  planeCount: number;
}

export interface ParallaxStoryVariant {
  id: string;
  title: string;
  subtitle?: string;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  sceneCount: number;
  layerCount: number;
  scenes: ParallaxStorySceneMeta[];
  thumbnailAssetId?: string;
  qa?: VisualQaSummary;
  createdAt: string;
}

export interface EphemeralSlideMediaToken {
  token: string;
  userId: string;
  reportId: string;
  assetId: string;
  expiresAt: number;
}

export interface WhitePaperMetric {
  label: string;
  value: string;
  note?: string;
}

export interface WhitePaperAsset {
  id: string;
  kind: WhitePaperAssetKind;
  figureNumber?: number;
  title: string;
  caption: string;
  sourceNote?: string;
  fileName: string;
  mimeType: string;
  width?: number;
  height?: number;
  prompt?: string;
  model?: string;
  byteSize?: number;
  qa?: VisualQaSummary;
  createdAt: string;
}

export interface InfographicVariant {
  id: string;
  assetId: string;
  orientation: InfographicOrientation;
  format?: InfographicFormat;
  renderMode?: InfographicRenderMode;
  svgAssetId?: string;
  carouselAssetIds?: string[];
  planAssetId?: string;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  title: string;
  caption?: string;
  driveUrl?: string;
  qa?: VisualQaSummary;
  createdAt: string;
}

export interface SlidesVariant {
  id: string;
  slidesId: string;
  slidesUrl: string;
  folderUrl?: string;
  title: string;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  deckMode: SlideDeckMode;
  slideCount?: number;
  narrativeArcName?: string;
  storyboardAssetId?: string;
  htmlAssetId?: string;
  handoutAssetId?: string;
  pptxAssetId?: string;
  thumbnailAssetId?: string;
  syncedToGoogleSlides?: boolean;
  qa?: VisualQaSummary;
  createdAt: string;
}

export type DocumentTemplateKind =
  | "executive_memo"
  | "prd_rfc"
  | "meeting_brief"
  | "lab_report"
  | "literature_review"
  | "whitepaper_export";

export interface GoogleDocVariant {
  id: string;
  docId: string;
  docUrl: string;
  folderUrl?: string;
  title: string;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  templateKind?: DocumentTemplateKind;
  markdownAssetId?: string;
  htmlAssetId?: string;
  docxAssetId?: string;
  wordCount?: number;
  syncedToGoogleDocs?: boolean;
  createdAt: string;
}

export interface VideoVariant {
  id: string;
  assetId: string;
  thumbnailAssetId?: string;
  vttAssetId?: string;
  mode: VideoProductionMode;
  aspectRatio: VideoAspectRatio;
  narrationFormat: VideoNarrationFormat;
  burnCaptions: boolean;
  style: ReportStyle;
  visualThemeId: string;
  visualThemeName: string;
  title: string;
  durationSeconds?: number;
  byteSize?: number;
  sceneCount?: number;
  chapters?: VideoChapter[];
  driveUrl?: string;
  qa?: VisualQaSummary;
  createdAt: string;
}

export interface WhitePaperReport {
  id: string;
  userId: string;
  actionItemId: string;
  query: string;
  title: string;
  subtitle?: string;
  abstract: string;
  keyMetrics?: WhitePaperMetric[];
  markdown: string;
  sources: GroundingSource[];
  userSources?: UserSourceAttachment[];
  userSourceCount?: number;
  assets: WhitePaperAsset[];
  style: ReportStyle;
  editorialVoice?: EditorialVoice;
  originKind?: ProjectOriginKind;
  whitePaperVariants?: WhitePaperVariant[];
  whitePaperActiveVariantId?: string;
  whitePaperVariantStatus?: WhitePaperVariantStatus;
  whitePaperVariantProgress?: number;
  whitePaperVariantStage?: string;
  whitePaperVariantError?: string;
  enrichStatus?: "queued" | "running" | "completed" | "failed";
  enrichStage?: string;
  enrichError?: string;
  citationCoverage?: number;
  qualityScore?: number;
  engine: string;
  status: WhitePaperJobStatus;
  stageLabel: string;
  progressPercent: number;
  wordCount: number;
  estimatedReadMinutes: number;
  googleDocId?: string;
  googleDocUrl?: string;
  googleDocThemeId?: string;
  googleDocVariants?: GoogleDocVariant[];
  googleDriveFolderUrl?: string;
  exportedToDriveAt?: string;
  googleSlidesId?: string;
  googleSlidesUrl?: string;
  googleSlidesFolderUrl?: string;
  googleSlidesTitle?: string;
  googleSlidesStyle?: ReportStyle;
  googleSlidesThemeId?: string;
  googleSlidesMode?: SlideDeckMode;
  googleSlidesCount?: number;
  googleSlidesVisualCount?: number;
  googleSlidesQaFixes?: number;
  googleSlidesStatus?: WhitePaperSlidesStatus;
  googleSlidesProgress?: number;
  googleSlidesStage?: string;
  googleSlidesError?: string;
  slidesVariants?: SlidesVariant[];
  narrativeArcName?: string;
  narrativeArcReasoning?: string;
  editorialScoreSummary?: string;
  exportedToSlidesAt?: string;
  googleSheetId?: string;
  googleSheetUrl?: string;
  googleSheetFolderUrl?: string;
  googleSheetTitle?: string;
  googleSheetTabCount?: number;
  googleSheetRowCount?: number;
  googleSheetStatus?: WhitePaperSheetStatus;
  googleSheetProgress?: number;
  googleSheetStage?: string;
  googleSheetError?: string;
  googleSheetThemeId?: string;
  googleSheetSpecAssetId?: string;
  googleSheetXlsxAssetId?: string;
  googleSheetHtmlAssetId?: string;
  sheetVariants?: SheetVariant[];
  exportedToSheetsAt?: string;
  infographicStatus?: WhitePaperInfographicStatus;
  infographicProgress?: number;
  infographicStage?: string;
  infographicOrientation?: InfographicOrientation;
  infographicStyle?: ReportStyle;
  infographicThemeId?: string;
  infographicAssetId?: string;
  infographicTitle?: string;
  infographicCaption?: string;
  infographicDriveUrl?: string;
  infographicError?: string;
  infographicVariants?: InfographicVariant[];
  exportedInfographicAt?: string;
  videoStatus?: WhitePaperVideoStatus;
  videoProgress?: number;
  videoStage?: string;
  videoMode?: VideoProductionMode;
  videoAspectRatio?: VideoAspectRatio;
  videoNarrationFormat?: VideoNarrationFormat;
  videoBurnCaptions?: boolean;
  videoStyle?: ReportStyle;
  videoThemeId?: string;
  videoAssetId?: string;
  videoThumbnailAssetId?: string;
  videoVttAssetId?: string;
  videoTitle?: string;
  videoDurationSeconds?: number;
  videoByteSize?: number;
  videoChapters?: VideoChapter[];
  videoDriveUrl?: string;
  videoError?: string;
  videoVariants?: VideoVariant[];
  exportedVideoAt?: string;
  parallaxStoryStatus?: WhitePaperParallaxStoryStatus;
  parallaxStoryProgress?: number;
  parallaxStoryStage?: string;
  parallaxStoryStyle?: ReportStyle;
  parallaxStoryThemeId?: string;
  parallaxStoryTitle?: string;
  parallaxStorySceneCount?: number;
  parallaxStoryLayerCount?: number;
  parallaxStoryThumbnailAssetId?: string;
  parallaxStoryActiveVariantId?: string;
  parallaxStoryError?: string;
  parallaxStoryVariants?: ParallaxStoryVariant[];
  exportedParallaxStoryAt?: string;
  tutorialStatus?: WhitePaperTutorialStatus;
  tutorialProgress?: number;
  tutorialStage?: string;
  tutorialStyle?: ReportStyle;
  tutorialThemeId?: string;
  tutorialTitle?: string;
  tutorialLearnerName?: string;
  tutorialSubject?: TutorialSubject;
  tutorialCoachingMode?: TutorialCoachingMode;
  tutorialProblemCount?: number;
  tutorialPageCount?: number;
  tutorialPdfAssetId?: string;
  tutorialHtmlAssetId?: string;
  tutorialTexAssetId?: string;
  tutorialThumbnailAssetId?: string;
  tutorialDriveUrl?: string;
  tutorialActiveVariantId?: string;
  tutorialError?: string;
  tutorialVariants?: TutorialVariant[];
  exportedTutorialAt?: string;
  studyDeckStatus?: WhitePaperStudyDeckStatus;
  studyDeckProgress?: number;
  studyDeckStage?: string;
  studyDeckTitle?: string;
  studyDeckCardCount?: number;
  studyDeckDueCount?: number;
  studyDeckActiveVariantId?: string;
  studyDeckError?: string;
  studyDeckVariants?: StudyDeckVariant[];
  explainerStatus?: WhitePaperExplainerStatus;
  explainerProgress?: number;
  explainerStage?: string;
  explainerTitle?: string;
  explainerDomain?: ExplainerDomainKind;
  explainerThemeId?: string;
  explainerControlCount?: number;
  explainerVisualCount?: number;
  explainerThumbnailAssetId?: string;
  explainerActiveVariantId?: string;
  explainerError?: string;
  explainerVariants?: InteractiveExplainerVariant[];
  exportedExplainerAt?: string;
  knowledgeMapStatus?: WhitePaperKnowledgeMapStatus;
  knowledgeMapProgress?: number;
  knowledgeMapStage?: string;
  knowledgeMapTitle?: string;
  knowledgeMapMode?: KnowledgeMapMode;
  knowledgeMapThemeId?: string;
  knowledgeMapNodeCount?: number;
  knowledgeMapEdgeCount?: number;
  knowledgeMapThumbnailAssetId?: string;
  knowledgeMapActiveVariantId?: string;
  knowledgeMapError?: string;
  knowledgeMapVariants?: KnowledgeMapVariant[];
  practiceExamStatus?: WhitePaperPracticeExamStatus;
  practiceExamProgress?: number;
  practiceExamStage?: string;
  practiceExamTitle?: string;
  practiceExamMode?: PracticeExamMode;
  practiceExamThemeId?: string;
  practiceExamQuestionCount?: number;
  practiceExamLastScorePercent?: number;
  practiceExamThumbnailAssetId?: string;
  practiceExamActiveVariantId?: string;
  practiceExamError?: string;
  practiceExamVariants?: PracticeExamVariant[];
  decisionMatrixStatus?: WhitePaperDecisionMatrixStatus;
  decisionMatrixProgress?: number;
  decisionMatrixStage?: string;
  decisionMatrixTitle?: string;
  decisionMatrixThemeId?: string;
  decisionMatrixOptionCount?: number;
  decisionMatrixWinnerName?: string;
  decisionMatrixThumbnailAssetId?: string;
  decisionMatrixActiveVariantId?: string;
  decisionMatrixError?: string;
  decisionMatrixVariants?: DecisionMatrixVariant[];
  shareToken?: string;
  shareUrl?: string;
  shareExpiresAt?: string;
  shareAllowStudentSync?: boolean;
  fullAudioStatus?: WhitePaperAudioStatus;
  fullAudioProgress?: number;
  fullAudioStage?: string;
  fullAudioAssetId?: string;
  fullAudioFileName?: string;
  fullAudioMimeType?: string;
  fullAudioDurationSeconds?: number;
  fullAudioByteSize?: number;
  fullAudioVoiceName?: string;
  fullAudioFormat?: AudioProductionFormat;
  fullAudioPodcastStyle?: PodcastStyle;
  fullAudioImmersive?: ImmersivePodcastSettings;
  fullAudioSourceHash?: string;
  fullAudioRunId?: string;
  fullAudioCohostVoiceName?: string;
  fullAudioError?: string;
  audioVariants?: AudioVariant[];
  audioActiveVariantId?: string;
  error?: string;
  createdAt: string;
  updatedAt: string;
}

export interface WhitePaperAssetBlob {
  assetId: string;
  fileName: string;
  mimeType: string;
  data: Buffer;
}

export interface Word {
  text: string;
  start: number;
  end: number;
  confidence: number;
  alternatives?: string[];
}

export interface Correction {
  index: number;
  from: string;
  to: string;
}

export interface ProofResult {
  text: string;
  corrected: string;
  corrections: Correction[];
  words: Word[];
}

export interface GroundingSource {
  uri: string;
  title: string;
}

export interface CalendarEventDraft {
  id?: string;
  sourceText?: string;
  title: string;
  description: string;
  start: string;
  end: string;
  allDay?: boolean;
  timeZone?: string;
  status: "pending" | "scheduled" | "failed" | "undone" | "dismissed";
  eventId?: string;
  synced?: string;
  error?: string;
  uncertain?: boolean;
  explicitCommand?: boolean;
  speaker?: string;
  conflictWarning?: string;
}

export interface TaskDraft {
  id?: string;
  sourceText?: string;
  title: string;
  notes: string;
  dueDate?: string;
  status: "pending" | "created" | "completed" | "failed" | "undone" | "dismissed";
  taskId?: string;
  synced?: string;
  error?: string;
  uncertain?: boolean;
  explicitCommand?: boolean;
  assignee?: string;
  requestedBy?: string;
}

export interface SearchQueryDraft {
  id?: string;
  sourceText?: string;
  query: string;
  notes?: string;
  condensed?: string;
  answer?: string;
  sources?: GroundingSource[];
  status: "pending" | "completed" | "failed" | "dismissed";
  error?: string;
  explicitCommand?: boolean;
  whitePaper?: boolean;
  requestedArtifact?: RequestedArtifactKind;
  requestedSlideCount?: number;
  requestedInfographicOrientation?: InfographicOrientation;
  audience?: string;
  instructions?: string;
}

export interface PlanPayload {
  ideasSummary: string;
  calendarEvents: CalendarEventDraft[];
  tasks: TaskDraft[];
  searchQueries: SearchQueryDraft[];
}

export type ActionItemKind = "calendarEvent" | "task" | "searchQuery";

export type ActionPriority = "low" | "normal" | "high" | "urgent";

export type ActionItemStatus =
  | "pending"
  | "scheduled"
  | "created"
  | "completed"
  | "failed"
  | "undone"
  | "dismissed";

export interface ActionItemRecord {
  id: string;
  userId: string;
  sessionId: string;
  kind: ActionItemKind;
  title: string;
  notes: string;
  status: ActionItemStatus;
  start?: string;
  end?: string;
  allDay?: boolean;
  timeZone?: string;
  dueDate?: string;
  uncertain: boolean;
  explicitCommand: boolean;
  sourceText?: string;
  speaker?: string;
  assignee?: string;
  requestedBy?: string;
  externalId?: string;
  syncedFingerprint?: string;
  condensedAnswer?: string;
  detailedAnswer?: string;
  sources?: GroundingSource[];
  whitePaperId?: string;
  whitePaperStatus?: WhitePaperJobStatus;
  whitePaperStage?: string;
  whitePaperProgress?: number;
  whitePaperFigureCount?: number;
  whitePaperWordCount?: number;
  googleDocUrl?: string;
  googleSlidesUrl?: string;
  googleSlidesStatus?: WhitePaperSlidesStatus;
  googleSlidesProgress?: number;
  googleSlidesCount?: number;
  googleSheetUrl?: string;
  googleSheetStatus?: WhitePaperSheetStatus;
  googleSheetProgress?: number;
  googleSheetTabCount?: number;
  googleSheetVariantCount?: number;
  infographicStatus?: WhitePaperInfographicStatus;
  infographicProgress?: number;
  infographicOrientation?: InfographicOrientation;
  infographicDriveUrl?: string;
  infographicVariantCount?: number;
  slidesVariantCount?: number;
  googleDocVariantCount?: number;
  videoStatus?: WhitePaperVideoStatus;
  videoProgress?: number;
  videoMode?: VideoProductionMode;
  videoDurationSeconds?: number;
  videoDriveUrl?: string;
  videoVariantCount?: number;
  parallaxStoryStatus?: WhitePaperParallaxStoryStatus;
  parallaxStoryCount?: number;
  tutorialStatus?: WhitePaperTutorialStatus;
  tutorialProgress?: number;
  tutorialCount?: number;
  tutorialProblemCount?: number;
  tutorialDriveUrl?: string;
  studyDeckStatus?: WhitePaperStudyDeckStatus;
  studyDeckProgress?: number;
  studyDeckCount?: number;
  studyDeckCardCount?: number;
  studyDeckDueCount?: number;
  explainerStatus?: WhitePaperExplainerStatus;
  explainerProgress?: number;
  explainerCount?: number;
  explainerControlCount?: number;
  explainerVisualCount?: number;
  knowledgeMapStatus?: WhitePaperKnowledgeMapStatus;
  knowledgeMapProgress?: number;
  knowledgeMapCount?: number;
  knowledgeMapNodeCount?: number;
  practiceExamStatus?: WhitePaperPracticeExamStatus;
  practiceExamProgress?: number;
  practiceExamCount?: number;
  practiceExamQuestionCount?: number;
  decisionMatrixStatus?: WhitePaperDecisionMatrixStatus;
  decisionMatrixProgress?: number;
  decisionMatrixCount?: number;
  decisionMatrixOptionCount?: number;
  userSourceCount?: number;
  requestedArtifact?: RequestedArtifactKind;
  requestedSlideCount?: number;
  requestedInfographicOrientation?: InfographicOrientation;
  deliverableAudience?: string;
  deliverableInstructions?: string;
  fullAudioStatus?: WhitePaperAudioStatus;
  fullAudioProgress?: number;
  fullAudioDurationSeconds?: number;
  fullAudioFormat?: AudioProductionFormat;
  audioVariantCount?: number;
  suggestedReminderListId?: string;
  suggestedReminderListName?: string;
  conflictWarning?: string;
  error?: string;
  pinned?: boolean;
  priority?: ActionPriority;
  tags?: string[];
  collectionName?: string;
  targetDate?: string;
  targetDateLabel?: string;
  createdAt: string;
  updatedAt: string;
}

export interface SessionMathStep {
  id?: string;
  explanation: string;
  latex: string;
  mathML?: string;
}

export interface SessionMathExpression {
  id: string;
  title: string;
  problemLatex?: string;
  problemMathML?: string;
  resultLatex: string;
  resultMathML?: string;
  steps: SessionMathStep[];
  note?: string;
  createdAt?: string;
}

export interface SessionVisualRecord {
  id: string;
  assetId: string;
  title: string;
  caption?: string;
  prompt?: string;
  mode: "graph" | "camera_remix" | "illustration";
  mimeType: string;
  aspectRatio?: "1:1" | "4:3" | "3:4" | "16:9";
  model?: string;
  createdAt?: string;
}

export interface SessionRecord {
  memoryEditedAt?: string;
  id: string;
  userId: string;
  title: string;
  rawText: string;
  correctedText?: string;
  liveSummary: string;
  ideasSummary: string;
  actionItemIds: string[];
  mathExpressions?: SessionMathExpression[];
  visuals?: SessionVisualRecord[];
  compactionRatio?: number;
  wordCount: number;
  createdAt: string;
  updatedAt: string;
}

export interface UserPreferences {
  autonomyMode: AutonomyMode;
  allowUncertain: boolean;
  enableDiarization: boolean;
  maxSpeakers: number;
  syncAppleCalendar: boolean;
  syncAppleReminders: boolean;
  appleRemindersDefaultListId?: string | null;
  showAppleRemindersInToday?: boolean;
  enableHaptics?: boolean;
  enableCompletionNotifications?: boolean;
  morningBriefingEnabled?: boolean;
  morningBriefingHour?: number;
  morningBriefingMinute?: number;
  brandKit?: BrandKit;
  voiceName?: string;
  liveThinkingLevel?: LiveThinkingLevel;
  reportStyle?: ReportStyle;
  editorialVoice?: EditorialVoice;
  defaultInfographicOrientation?: InfographicOrientation;
  defaultInfographicThemeId?: string;
  defaultSlidesThemeId?: string;
  defaultDocThemeId?: string;
  defaultVideoThemeId?: string;
  defaultVideoMode?: VideoProductionMode;
  defaultVideoAspectRatio?: VideoAspectRatio;
  defaultVideoBurnCaptions?: boolean;
  defaultTutorialLearnerName?: string;
  defaultTutorialCoachingMode?: TutorialCoachingMode;
  defaultTutorialThemeId?: string;
  timeZone: string;
  updatedAt: string;
}

export interface WidgetSnapshot {
  generatedAt: string;
  autonomyMode: AutonomyMode;
  allowUncertain: boolean;
  pendingApprovalsCount: number;
  openTasksCount: number;
  completedTodayCount: number;
  overdueTasksCount: number;
  nextEvent: ActionItemRecord | null;
  topTasks: ActionItemRecord[];
  pendingApprovals: ActionItemRecord[];
  dailyHeadline: string;
  recentSessionTitle?: string;
}

export interface DailyBriefing {
  generatedAt: string;
  greeting: string;
  headline: string;
  focusBullets: string[];
  conflicts: Array<{ proposedTitle: string; conflictingTitle: string; window: string }>;
  upcomingEvents: ActionItemRecord[];
  priorityTasks: ActionItemRecord[];
  pendingApprovalsCount: number;
}
