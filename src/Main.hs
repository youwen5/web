module Main where

import Compilers
import Constants
import PhotoFeed (
  Manifest (updatedAt),
  atom,
  defaultManifest,
  defaultPhoto,
  entry,
  photoToEntry,
  photos,
 )
import Templates
import Utils

import Data.Aeson (decode)
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified
import Data.Maybe (fromMaybe)
import Data.UnixTime (UnixTime (..), formatUnixTime, webDateFormat)
import Data.Version (showVersion)
import Hakyll
import System.Environment.Blank (getEnvDefault)
import System.FilePath (
  dropExtension,
  replaceBaseName,
  replaceExtension,
  takeBaseName,
  takeDirectory,
  takeFileName,
  (</>),
 )
import System.Info
import Text.Blaze.Html.Renderer.String
import Text.Pandoc (
  HTMLMathMethod (MathML),
  ReaderOptions (ReaderOptions),
  WriterOptions (writerHTMLMathMethod),
 )
import Text.Pandoc.UTF8 (toString)
import Text.Read (readMaybe)

main :: IO ()
main = generateSite

data EnvData = EnvData {gitHash :: IO String, ghcVersion :: String, lastCommitTimestamp :: IO UnixTime}

envData :: EnvData
envData =
  EnvData
    { gitHash = getEnvDefault "GIT_COMMIT_HASH" "PLACEHOLDER_HASH"
    , ghcVersion = showVersion compilerVersion
    , lastCommitTimestamp = do
        x <- getEnvDefault "LAST_COMMIT_TIMESTAMP" "0"
        pure $ UnixTime (fromMaybe 0 $ readMaybe x) 0
    }

generateSite :: IO ()
generateSite = do
  gitHash' <- gitHash envData
  lastCommitTimestamp' <- lastCommitTimestamp envData
  formattedTime <- formatUnixTime webDateFormat lastCommitTimestamp'
  let extraContext =
        constField "commit-hash" gitHash'
          <> constField "ghc-version" (ghcVersion envData)
          <> constField "last-commit-timestamp" (toString formattedTime)
  let defaultContext =
        extraContext
          <> rednoiseContext
  let postContext = extraContext <> Utils.postContext
  hakyll $ do
    match "images/*" $ do
      sameRoute
      compile copyFileCompiler

    match "static/**" $ do
      sameRoute
      compile copyFileCompiler

    match "fonts/*" $ do
      sameRoute
      compile copyFileCompiler

    match "web-out/*" $ do
      sameRoute
      compile copyFileCompiler

    match "root/favicon.ico" $ do
      reroute takeFileName
      compile copyFileCompiler

    match "css/main.css" $ do
      sameRoute
      compile $ makeCompiler tailwindProcessor >>= universalOptimizer

    match "css/giscus.css" $ do
      sameRoute
      compile $
        getResourceBody
          >>= relativizeUrls
          >>= universalOptimizer

    match "root/photos/gallery.typ" $ do
      reroute toRootHTML
      compile $
        typstIndexCompiler defaultContext
          >>= blazeTemplater (photoTemplate True) defaultContext
          >>= relativizeUrls
          >>= universalOptimizer

    match "root/photos/viewer.html" $ do
      reroute toRootHTML
      compile $
        getResourceBody
          >>= blazeTemplater (photoTemplate False) defaultContext
          >>= relativizeUrls
          >>= universalOptimizer

    match "posts/**.typ" $ do
      reroute toRootHTML

      compile $
        typstHtmlCompiler postContext
          >>= saveSnapshot snapshotDir
          >>= blazeTemplater Templates.postTemplate postContext
          >>= relativizeUrls
          >>= universalOptimizer

    match "microblog/**.typ" $ do
      reroute $ ("notes" </>) . (</> "index.html") . takeBaseName

      compile $
        getResourceBody
          >>= saveSnapshot "raw"
          >> typstHtmlCompiler postContext
          >>= saveSnapshot snapshotDir
          >>= blazeTemplater Templates.noteTemplate postContext
          >>= relativizeUrls
          >>= universalOptimizer

    match "microblog/**.md" $ do
      reroute $ ("notes" </>) . (</> "index.html") . takeBaseName

      compile $
        getResourceBody
          >>= saveSnapshot "raw"
          >> pandocCompilerWith
            defaultHakyllReaderOptions
            (defaultHakyllWriterOptions{writerHTMLMathMethod = MathML})
          >>= saveSnapshot snapshotDir
          >>= blazeTemplater Templates.noteTemplate postContext
          >>= relativizeUrls
          >>= universalOptimizer

    create ["archive.html"] $ do
      reroute expandRoute
      compile $ do
        posts <- loadAll "posts/**"
        let archiveCtx =
              listField "posts" postContext (return posts)
                <> constField "title" "Archives"
                <> defaultContext
        makeItem ""
          >>= blazeTemplater Templates.archivePage archiveCtx
          >>= blazeTemplater Templates.archiveTemplate archiveCtx
          >>= relativizeUrls
          >>= universalOptimizer

    create ["notes.html"] $ do
      reroute expandRoute
      compile $ do
        posts <- loadAllSnapshots "microblog/**" snapshotDir
        let archiveCtx =
              listField "notes" postContext (pure posts)
                <> constField "title" "Notes"
                <> defaultContext
        makeItem ""
          >>= blazeTemplater Templates.notesPage archiveCtx
          >>= blazeTemplater Templates.archiveTemplate archiveCtx
          >>= relativizeUrls
          >>= universalOptimizer

    create ["explore.html"] $ do
      reroute expandRoute
      compile $ do
        posts <- loadAll "posts/**"
        let exploreCtx =
              listField "posts" postContext (return posts)
                <> constField "title" "Explore"
                <> defaultContext
        makeItem ""
          >>= blazeTemplater Templates.explorePage exploreCtx
          >>= blazeTemplater Templates.defaultTemplate exploreCtx
          >>= relativizeUrls
          >>= universalOptimizer

    match ("root/index.typ" .||. "root/404.typ") $ do
      reroute $ takeFileName . flip replaceExtension "html"
      compile $
        typstIndexCompiler defaultContext
          >>= blazeTemplater indexTemplate defaultContext
          >>= universalOptimizer

    match
      ( "root/teaching/what-computers-cannot-do/course-notes.typ"
          .||. "root/teaching/theorem-proving-in-lean/course-notes.typ"
      )
      $ version "pdf"
      $ do
        reroute $ \p ->
          dropFirstParent $
            takeDirectory p
              </> ( (takeFileName . flip replaceBaseName "course-notes")
                      . (takeFileName . flip replaceExtension "pdf")
                  )
                p
        compile typstPdfCompiler

    match ("cv/index.typ" .||. "cv/short.typ") $ do
      route $ setExtension "html"
      compile $
        typstHtmlCompiler defaultContext
          >>= blazeTemplater Templates.cvTemplate defaultContext
          >>= relativizeUrls
          >>= universalOptimizer

    match "cv/index.typ" $ version "pdf" $ do
      reroute $ \p ->
        takeDirectory p
          </> ( (takeFileName . flip replaceBaseName "youwen-wu-cv-full")
                  . (takeFileName . flip replaceExtension "pdf")
              )
            p
      compile typstPdfCompiler

    match "cv/short.typ" $ version "pdf" $ do
      reroute $ \p ->
        takeDirectory p
          </> ( (takeFileName . flip replaceBaseName "youwen-wu-cv-short")
                  . (takeFileName . flip replaceExtension "pdf")
              )
            p
      compile typstPdfCompiler

    match "root/**.typ" $ do
      reroute toRootHTML

      compile $
        typstHtmlCompiler defaultContext
          >>= blazeTemplater Templates.defaultTemplate defaultContext
          >>= relativizeUrls
          >>= universalOptimizer

    match "root/photos/manifest.json" $ do
      reroute $ \p ->
        dropFirstParent $
          takeDirectory p
            </> ( (takeFileName . flip replaceBaseName "feed")
                    . (takeFileName . flip replaceExtension "xml")
                )
              p
      compile $
        photoFeedCompiler defaultContext

    create ["atom.xml"] $ makePostsFeed renderAtom
    create ["feed.xml"] $ makePostsFeed renderRss
    create ["feed.json"] $ makePostsFeed renderJson

    create ["notes/atom.xml"] $ makeNotesFeed renderAtom
    create ["notes/feed.xml"] $ makeNotesFeed renderRss
    create ["notes/feed.json"] $ makeNotesFeed renderJson

photoFeedCompiler :: Context t -> Compiler (Item String)
photoFeedCompiler ctx = do
  manifest <- getResourceLBS
  makeItem $ do
    let decoded = Data.Maybe.fromMaybe defaultManifest $ decode $ itemBody manifest
    atom
      (updatedAt decoded)
      (map photoToEntry $ photos decoded)
