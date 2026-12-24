
library("methods")
library("agricolae")
library("dplyr")
library("tidyr")


set.seed(54326)

##### Getting data #####
args = commandArgs(trailingOnly = TRUE)

pheno <- read.table(args[1], sep = "\t", header = TRUE)
study_trait <- args[2]
imputPheno <- args[3]
stability_method <- args[4]
jsonFile <- args[5]
graphFile <- args[6]
messageFile <- args[7]
jsonSummary <- args[8]


# A dataset without selected traits gives the trait with its ontology id: the columns below have none
study_trait <- sub("\\|CO_.*","",study_trait)
study_trait <- gsub("\\."," ",study_trait)

# Writes the message shown to the user and ends the script without a result
stop_with_message <- function(text){
  cat(text, "\n")
  write(text, messageFile)
  quit(save = "no", status = 0)
}

#Making names standard
names <- colnames(pheno)
new_names <- gsub(".CO.*","", names)
new_names <- gsub("\\."," ",new_names)
colnames(pheno) <- new_names

## Function for pheno imputation
pheno_imputation <- function(inData){
  library(mice)
  
  # mice needs syntactic column names: the environments get their names back below
  envNames <- as.character(sort(unique(inData$Env)))
  inData$Env <- factor(paste0("Env", match(as.character(inData$Env), envNames)))
  dat_imput <- spread(inData, Env, Yield)
  #pmm is is the predictive mean matching
  pre_imputed <- mice(dat_imput,  method = "mean", m = 3, maxit = 10)
  final_imputed <- complete(pre_imputed, 1)
  
  final_imputed <- gather(final_imputed, "Env", "Yield", -c("Gen","Rep"))
  final_imputed$Env <- envNames[as.integer(sub("^Env", "", final_imputed$Env))]
  cat("Imputation ok!\n")
  return(final_imputed)
}

imputation_accuracy <- function(checkDF, fMissing){
  checkDF$Gen <- as.character(checkDF$Gen)
  checkDF$Env <- as.character(checkDF$Env)
  
  realData <- pheno_imputation(checkDF)
  
  # Subseting to check imputation accuracy
  realData <- realData[order(realData$Gen, realData$Env), ]
  data_missing <- sample(rownames(realData), nrow(realData)*fMissing)
  testindDF <- realData
  testindDF <- testindDF[order(testindDF$Gen, testindDF$Env), ]
  testindDF[rownames(testindDF)%in% data_missing, "Yield"] <- NA
  
  testindDF$Gen <- as.factor(testindDF$Gen)
  testindDF$Env <- as.factor(testindDF$Env)
  testindDF$Rep <- as.factor(testindDF$Rep)
  
  imputed_test <- pheno_imputation(testindDF)
  imputed_test <- imputed_test[order(imputed_test$Gen, imputed_test$Env), ]
  cat("Imputation accuracy ok!\n")
  corrImput <- cor(realData$Yield,imputed_test$Yield, use = "complete")
  return(corrImput)
  
}



# Setting dataframe to required format
pheno <- pheno[,colnames(pheno) %in% c("studyYear", "locationName", "germplasmName", "replicate", "entryType", study_trait[1])]

# An environment is one location in one year
pheno$environment <- ifelse(is.na(pheno$studyYear), as.character(pheno$locationName),
                            paste(pheno$locationName, pheno$studyYear))


########################################
#           Quality Control            #
# Checking conditions to run analysis  #
#                                      #
########################################

# Some breeding programs are using accession named Filler
pheno <- pheno[!tolower(pheno$germplasmName) %in% "filler",]

# A plot without a replicate number has no place in the model
pheno <- pheno[!is.na(pheno$replicate),]

# Taking test accessions
testReps <- pheno$replicate[pheno$entryType %in% "test"]
if(length(testReps) == 0){
  stop_with_message("The dataset has no plots of test accessions with a replicate number.")
}
nReps <- max(testReps)

# Number of reps may be different for checks
# Fixing here
pheno <- pheno[pheno$replicate <= nReps,]

# Preparing dataset for for analysis
dat1 <- pheno %>% dplyr::select(germplasmName, environment, replicate, trait=study_trait[1])

fMissing <- nrow(dat1[is.na(dat1$trait),])/nrow(dat1)

summaryData <- data.frame(mean = mean(dat1[,4], na.rm=TRUE),
													min = min(dat1[,4], na.rm=TRUE),
													maxV = max(dat1[,4], na.rm=TRUE),
													sdV = sd(dat1[,4], na.rm=TRUE),
													missing = fMissing
													)

myJson <- jsonlite::toJSON(summaryData)
jsonlite::write_json(myJson, jsonSummary)

if(fMissing >= 0.4){
  stop_with_message("The frequency of missing data is too high. Please, check the dataset.")
}
if(nReps == 1 && stability_method == "gge"){
  stop_with_message("The number of replication must be greater than 1 for gge.")
}


find_duplications <- function(inData){
  # Step 1: Identify duplicate rows based on the combination of four columns
  duplicated_rows <- duplicated(inData[, c("Gen", "Env", "Rep")])
  
  # Step 2: Calculate the average of 'Yield' for each unique combination of the four columns
  averages <- aggregate(Yield ~ Gen + Env + Rep, data = inData, FUN = mean)
  
  # Step 3: Replace the duplicated rows with the calculated average
  pheno_unique <- inData[!duplicated_rows, ]  # Keep only unique rows
  pheno_unique <- merge(pheno_unique, averages, by = c("Gen", "Env", "Rep"), all.x = TRUE)
  
  # If there are any missing values (for rows that were not duplicated), fill them with the original 'Yield'
  pheno_unique$Yield <- ifelse(is.na(pheno_unique$Yield.y), pheno_unique$Yield.x, pheno_unique$Yield.y)
  
  # Remove unnecessary columns (if needed)
  pheno_unique <- pheno_unique[, !(names(pheno_unique) %in% c("Yield.x", "Yield.y"))]

  return(pheno_unique)
  
  # View the resulting data frame
}


dat1$germplasmName <- as.factor(dat1$germplasmName)
dat1$environment <- as.factor(dat1$environment)
dat1$replicate <- as.factor(dat1$replicate)
dat1$trait <- as.double(dat1$trait)

dat1 <- dat1[order(dat1$germplasmName, dat1$environment), ]
colnames(dat1) <- c("Gen", "Env", "Rep", "Yield")


# An environment without any value is not an environment of this trait
dat1 <- droplevels(dat1[dat1$Env %in% dat1$Env[!is.na(dat1$Yield)],])

nEnv <- length(unique(dat1$Env))
if(nEnv < 3){
  stop_with_message(paste0("The stability analysis needs at least 3 environments (a location in a year) with values for the trait. This dataset has ", nEnv, "."))
}
if(length(unique(dat1$Gen[!is.na(dat1$Yield)])) < 3){
  stop_with_message("The stability analysis needs at least 3 accessions with values for the trait.")
}

dat2 <- find_duplications(dat1)

if(imputPheno == "imput_yes"){
  testCor <- imputation_accuracy(dat2, fMissing)
  dat2 <- pheno_imputation(dat2)
  cat("The imputation accuracy is: ", sprintf("%.3f",testCor), "\n")
}

# A missing plot is left out: the mean of the accession in the environment comes from
# its other plots. Without any plot in an environment there is no mean to analyze.
dat2 <- droplevels(dat2[!is.na(dat2$Yield),])
dat2$Gen <- as.factor(dat2$Gen)
dat2$Env <- as.factor(dat2$Env)
cellCounts <- table(dat2$Gen, dat2$Env)
# accessions without any value are no longer levels of dat2
noValues <- setdiff(as.character(unique(dat1$Gen)), rownames(cellCounts))
emptyCells <- which(cellCounts == 0, arr.ind = TRUE)
emptyNames <- c(noValues, paste0(rownames(cellCounts)[emptyCells[,1]], rep(" in ", nrow(emptyCells)),
                                 colnames(cellCounts)[emptyCells[,2]]))
if(length(emptyNames) > 0){
  shown <- paste(head(emptyNames, 5), collapse = "; ")
  if(length(emptyNames) > 5){
    shown <- paste0(shown, "; and ", length(emptyNames) - 5, " more")
  }
  stop_with_message(paste0("Every accession needs at least one value in every environment (a location in a year). No value for: ",
                           shown, ". Please, check the dataset or use the phenotype imputation."))
}

# Mean of each accession in each environment
cellMeans <- tapply(dat2$Yield, list(dat2$Gen, dat2$Env), mean)


if(stability_method=="ammi"){

  # Running AMMI model
	model <- tryCatch({
	  if(nReps == 1){
	    # One replicate has no error term: the model is fitted to the means, REP is their number of replicates
	    meansDF <- as.data.frame.table(cellMeans, responseName = "Yield")
	    with(meansDF, AMMI(Var2, Var1, 1, Yield, console=FALSE))
	  }else{
	    with(dat2, AMMI(Env, Gen, Rep, Yield, console=FALSE))
	  }
	}, error = function(e) {
	  stop_with_message(paste0("An error occurred: ", conditionMessage(e)))
	})

	index<-index.AMMI(model)
	index <- tibble::rownames_to_column(index, "Accession")
	indexDF <- data.frame(Accession = index$Accession, ASV = index$ASV, Rank = index$rASV)

	# Adding a column to scale ASV
	# This column will be used to plot stability lines
	slopes <- data.frame(Accession = index$Accession, slope = index$ASV, scaled= "NA")
	slopes$scaled <-as.vector(scale(slopes$slope, center = T, scale = F))
	indexDF <- left_join(indexDF, slopes, by="Accession")

	# Means and GxE effects of each accession in each environment
	myMeans <- data.frame(Accession = model$means$GEN, location = model$means$ENV,
	                      Effect = as.vector(model$means$RESIDUAL), means = model$means$Yield)

	# Combining accession, environments, effects, rank, averages, slopes
	finalDF <- left_join(myMeans, indexDF, by="Accession") %>% dplyr::select(Accession, location, Effect, Rank, means, slope, scaled)
	if(imputPheno == "imput_yes"){finalDF$imputAcc <- testCor}
	finalDF <- finalDF[order(finalDF$Rank, -finalDF$Effect),]

	myJson <- jsonlite::toJSON(finalDF)
	jsonlite::write_json(myJson, jsonFile)

	if(nReps == 1){
	  write("The dataset has one replicate: AMMI was fitted to the single values, without an error term, so the significance of the interaction cannot be tested.", messageFile)
	}

}else if(stability_method=="gge"){

	# GGE biplot (Yan and Kang, 2003): singular value decomposition of the means centered by
	# environment, which keeps the genotype effect (G) and the interaction (GE)
	centered <- sweep(cellMeans, 2, colMeans(cellMeans))
	decomposition <- svd(centered)
	explained <- 100 * decomposition$d^2 / sum(decomposition$d^2)

	# Genotype-focused scaling: the singular values go to the accessions
	genScores <- decomposition$u[,1:2] %*% diag(decomposition$d[1:2])
	envScores <- decomposition$v[,1:2]
	# The sign of a component is arbitrary: the environments point to the positive side
	signs <- ifelse(colSums(envScores) < 0, -1, 1)
	genScores <- sweep(genScores, 2, signs, "*")
	envScores <- sweep(envScores, 2, signs, "*")

	# Average environment axis: the projection on it is the performance of an accession,
	# the distance to it is the instability
	axis <- colMeans(envScores)
	axis <- axis / sqrt(sum(axis^2))
	performance <- as.vector(genScores %*% axis)
	instability <- abs(as.vector(genScores %*% c(-axis[2], axis[1])))

	# The ideal accession is on the axis, as far as the longest accession vector.
	# The closer to it, the better the rank
	ideal <- max(sqrt(rowSums(genScores^2)))
	idealDistance <- sqrt((performance - ideal)^2 + instability^2)

	scoresDF <- data.frame(Accession = rownames(cellMeans), PC1 = genScores[,1], PC2 = genScores[,2],
	                       performance = performance, instability = instability,
	                       genotypeRank = rank(idealDistance, ties.method = "min"))

	finalDF <- as.data.frame.table(cellMeans, responseName = "means", stringsAsFactors = FALSE)
	colnames(finalDF)[1:2] <- c("Accession", "location")
	finalDF$locationRank <- ave(-finalDF$means, finalDF$location, FUN = function(x) rank(x, ties.method = "min"))
	finalDF <- left_join(finalDF, scoresDF, by = "Accession")
	if(imputPheno == "imput_yes"){finalDF$imputAcc <- testCor}
	finalDF <- finalDF[order(finalDF$genotypeRank, finalDF$location),]

	# Saving Json
	myJson <- jsonlite::toJSON(finalDF, digits = 6)
	jsonlite::write_json(myJson, jsonFile)

	## Preparing Graphic dataset. The environment vectors are stretched to the size of the
	## accession scores to be readable in the same plot
	stretch <- ideal / max(sqrt(rowSums(envScores^2)))
	finalGraph <- rbind(
	  data.frame(Accession = scoresDF$Accession, type = "accession", PC1 = scoresDF$PC1, PC2 = scoresDF$PC2),
	  data.frame(Accession = colnames(cellMeans), type = "environment", PC1 = envScores[,1] * stretch, PC2 = envScores[,2] * stretch)
	)
	finalGraph$explained1 <- explained[1]
	finalGraph$explained2 <- explained[2]

	graphicJson <- jsonlite::toJSON(finalGraph, digits = 6)
	jsonlite::write_json(graphicJson, graphFile)
}
