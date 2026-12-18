{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE DeriveGeneric #-}

module Main where

import Control.Concurrent.MVar
import Control.Monad (join)
import Data.Aeson
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.Char8 as BS
import Data.HashMap.Strict (HashMap)
import qualified Data.HashMap.Strict as HM
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Clock.POSIX (getPOSIXTime, posixSecondsToUTCTime)
import Data.Time.Format (formatTime, defaultTimeLocale)
import GHC.Generics (Generic)
import Network.HTTP.Simple (httpLBS, parseRequest, getResponseStatusCode, getResponseBody)
import Network.HTTP.Types
import Network.Wai
import Network.Wai.Handler.Warp (run)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

-- ==================== Configuration ====================

data Config = Config
  { listenPort           :: !Int
  , binanceApi           :: !Text
  , maxRequestsPerMinute :: !Int
  , enableWhitelist      :: !Bool
  , whitelistIps         :: ![Text]
  } deriving (Show, Generic)

instance FromJSON Config where
  parseJSON = withObject "Config" $ \o -> Config
    <$> o .: "listen_port"
    <*> o .: "binance_api"
    <*> o .: "max_requests_per_minute"
    <*> o .: "enable_whitelist"
    <*> o .: "whitelist_ips"

loadConfig :: FilePath -> IO Config
loadConfig path = do
  content <- LBS.readFile path
  case eitherDecode content of
    Left err -> do
      hPutStrLn stderr $ "Failed to parse config.json: " ++ err
      exitFailure
    Right cfg -> pure cfg

-- ==================== Rate Limiting ====================

type RateStore = HashMap Text [Double]

checkRateLimit :: MVar RateStore -> Text -> Int -> IO Bool
checkRateLimit store ip limit = do
  now <- realToFrac <$> getPOSIXTime
  modifyMVar store $ \m -> do
    let timestamps = fromMaybe [] (HM.lookup ip m)
        fresh      = filter (\ts -> now - ts < 60) timestamps
        allowed    = length fresh < limit
        updated    = if allowed then now : fresh else fresh
    pure (HM.insert ip updated m, allowed)

-- ==================== IP Helpers ====================

extractIp :: Request -> Text
extractIp req = T.takeWhile (/= ':') $ T.pack (show (remoteHost req))

isAllowedIp :: Config -> Text -> Bool
isAllowedIp cfg ip
  | not (enableWhitelist cfg) = True
  | ip `elem` whitelistIps cfg = True
  | ip `elem` ["127.0.0.1", "::1", "localhost"] = True
  | otherwise = False

-- ==================== Helpers ====================

toCleanString :: Value -> Text
toCleanString (String s) = s
toCleanString (Number n) = T.pack $ show (floor n :: Integer)
toCleanString _ = ""

formatTimeMs :: Integer -> Text
formatTimeMs ms =
  let sec = fromIntegral ms / 1000
      utc = posixSecondsToUTCTime sec
  in T.pack $ formatTime defaultTimeLocale "%Y%m%d%H%M%S" utc

toMarker :: Text -> Text -> Text
toMarker openS closeS =
  case (readMaybe openS, readMaybe closeS) of
    (Just o, Just c) ->
      if abs (c - o) < 1e-8 then "F"
      else if c > o then "U"
      else "D"
    _ -> "F"
  where
    readMaybe :: Text -> Maybe Double
    readMaybe s = case reads (T.unpack s) of
                    [(v, "")] -> Just v
                    _         -> Nothing

extractMarker :: Value -> Text
extractMarker (Object o) =
  case KM.lookup "marker" o of
    Just (String s) -> s
    _               -> ""
extractMarker _ = ""

-- ==================== Query Parsing ====================

queryParam :: Query -> BS.ByteString -> Maybe Text
queryParam qs key = TE.decodeUtf8 <$> join (lookup key qs)

-- ==================== Application ====================

app :: Config -> MVar RateStore -> Application
app cfg rateStore req respond = do
  let path = rawPathInfo req
  case path of
    "/kline" -> handleKline cfg rateStore req respond
    "/health" -> respond $ responseLBS status200 [("Content-Type", "application/json")]
                   "{\"status\":\"ok\"}"
    _ -> respond $ responseLBS status404 [("Content-Type", "text/plain")] "Not Found"

handleKline :: Config -> MVar RateStore -> Request -> (Response -> IO ResponseReceived) -> IO ResponseReceived
handleKline cfg rateStore req respond = do
  let ip = extractIp req
  if not (isAllowedIp cfg ip)
    then respond $ responseLBS status403 [("Content-Type", "application/json")]
           "{\"error\":\"forbidden\"}"
    else do
      allowed <- checkRateLimit rateStore ip (maxRequestsPerMinute cfg)
      if not allowed
        then respond $ responseLBS status429 [("Content-Type", "application/json")]
               "{\"error\":\"too many requests\"}"
        else do
          let qs = queryString req
              symbol   = fromMaybe "BTCUSDT" (queryParam qs "symbol")
              interval = fromMaybe "1m"      (queryParam qs "interval")
              limitStr = fromMaybe "50"      (queryParam qs "limit")
              limit    = max 1 (min 1000 (read (T.unpack limitStr) :: Int))

          let base = T.unpack $ T.dropWhileEnd (== '/') (binanceApi cfg)
              url  = base ++ "/api/v3/uiKlines"
                     ++ "?symbol="   ++ T.unpack symbol
                     ++ "&interval=" ++ T.unpack interval
                     ++ "&limit="    ++ show limit

          response <- httpLBS =<< parseRequest url
          let status = getResponseStatusCode response
          if status /= 200
            then respond $ responseLBS status502 [("Content-Type", "application/json")]
                   "{\"error\":\"bad gateway\"}"
            else do
              let body = getResponseBody response
              case decode body :: Maybe [[Value]] of
                Nothing -> respond $ responseLBS status502 [("Content-Type", "application/json")]
                             "{\"error\":\"bad gateway\"}"
                Just klines -> do
                  let items = map (toItem symbol interval) klines
                      markers = T.concat (map extractMarker items)
                      result = object
                        [ "symbol" .= symbol
                        , "interval" .= interval
                        , "limit" .= limit
                        , "count" .= length items
                        , "markers" .= markers
                        , "legend" .= ("U=Up (Bullish), D=Down (Bearish), F=Flat" :: Text)
                        , "data" .= items
                        ]
                  respond $ responseLBS status200 [("Content-Type", "application/json")]
                    (encode result)

toItem :: Text -> Text -> [Value] -> Value
toItem _ _ k
  | length k < 12 = object ["marker" .= ("F" :: Text)]
  | otherwise =
      let openTime  = toCleanString (k !! 0)
          open_     = toCleanString (k !! 1)
          high      = toCleanString (k !! 2)
          low       = toCleanString (k !! 3)
          close     = toCleanString (k !! 4)
          amo       = toCleanString (k !! 5)
          closeTime = toCleanString (k !! 6)
          amoPrice  = toCleanString (k !! 7)
          amoNum    = toCleanString (k !! 8)
          amoBuy    = toCleanString (k !! 9)
          amoBuyP   = toCleanString (k !! 10)
          unknown   = toCleanString (k !! 11)
          dateStr   = case reads (T.unpack openTime) of
                        [(ms, "")] -> formatTimeMs ms
                        _          -> openTime
          marker    = toMarker open_ close
      in object
           [ "date_str" .= dateStr
           , "open" .= open_
           , "close" .= close
           , "high" .= high
           , "low" .= low
           , "amo" .= amo
           , "data_time" .= ("" :: Text)
           , "open_time" .= openTime
           , "close_time" .= closeTime
           , "amo_price" .= amoPrice
           , "amo_num" .= amoNum
           , "amo_buy" .= amoBuy
           , "amo_buy_price" .= amoBuyP
           , "unknown" .= unknown
           , "marker" .= marker
           ]

-- ==================== Main ====================

main :: IO ()
main = do
  args <- getArgs
  let configPath = case args of
                     (p:_) -> p
                     _     -> "config.json"

  cfg <- loadConfig configPath
  rateStore <- newMVar HM.empty

  let port = listenPort cfg
  putStrLn $ "Starting Binance Kline Markers (Haskell) on port " ++ show port
  putStrLn $ "Config loaded from: " ++ configPath
  putStrLn $ "Example: curl \"http://127.0.0.1:" ++ show port ++ "/kline?symbol=BTCUSDT&interval=15m&limit=100\""

  run port (app cfg rateStore)